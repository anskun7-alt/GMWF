// lib/pages/donations/donation_boxes_screen.dart
//
// Donation Box management (tab of the Donations screen and of the Office boy desk):
//  - Box Registry and Person Audit & Risk Matrix, each a dense sortable table
//  - Register / Edit / Open Box / Report Incident / Assign Replacement dialogs
//  - Box record panel (info + opening history) and yearly report with Excel download
//
// Rebuilt 2026-12-02 on the Office ERP kit (lib/widgets/erp/office_erp.dart):
// slim stat strip, a work card with view tabs, search, status / sort filter,
// Show / hide by area (OfficeErpPickFilter), OfficeErpTable lists and a
// right-hand OfficeErpDetailPanel (bottom sheet on narrow screens) instead of
// the big cards. The host screen draws the page header. Data, rules and
// storage are unchanged. Colours come from context.comfort only.

import 'package:flutter/material.dart';
import 'package:gmwf/widgets/gmwf_pickers.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../../models/donation_box_models.dart';
import '../../models/donation_models.dart';
import '../../services/donation_box_storage.dart';
import '../../services/donations_local_storage.dart';
import '../../theme/role_theme_provider.dart';
import '../../theme/app_theme.dart';
import 'package:gmwf_ui/gmwf_ui.dart' hide AppToast;
import 'package:gmwf/design/components/app_toast.dart';
import '../../widgets/erp/office_erp.dart';
import 'donations_shared.dart';

TextStyle _tabular(TextStyle s) => s.copyWith(fontFeatures: const [FontFeature.tabularFigures()]);

/// Status label, tone and icon of a box (same order of checks as the old card).
(String, Color, IconData) _boxStatus(BuildContext context, DonationBox box) {
  final c = context.comfort;
  if (box.isSnatched) return ('Snatched', c.danger, Icons.warning_rounded);
  if (box.isStolen) return ('Stolen', c.warning, Icons.warning_amber_rounded);
  if (box.isBroken) return ('Broken', c.warning, Icons.build_circle_rounded);
  if (box.isReplaced) return ('Replaced', c.info, Icons.sync_alt_rounded);
  if (!box.isActive) return ('Inactive', c.textSecondary, Icons.pause_circle_rounded);
  if (box.isOverdue) return ('Overdue ${box.daysSinceLastOpened ?? 30}d', c.danger, Icons.warning_amber_rounded);
  return (box.lastOpenedDate != null ? '${box.daysSinceLastOpened}d ago' : 'New', c.success, Icons.check_circle_rounded);
}

Widget _boxStatusChip(BuildContext context, DonationBox box) {
  final (label, tone, icon) = _boxStatus(context, box);
  return OfficeErpChip(label, color: tone, icon: icon);
}

// ─────────────────────────────────────────────────────────────────────────────
// DONATION BOXES WIDGET (embeddable in tab)
// ─────────────────────────────────────────────────────────────────────────────

class DonationBoxesWidget extends StatefulWidget {
  final String branchId;
  final String branchName;
  final String username;
  final UserRole role;

  const DonationBoxesWidget({
    super.key,
    required this.branchId,
    required this.branchName,
    this.username = '',
    this.role = UserRole.staff,
  });

  @override
  State<DonationBoxesWidget> createState() => _DonationBoxesWidgetState();
}

class _DonationBoxesWidgetState extends State<DonationBoxesWidget> {
  List<DonationBox> _boxes = [];
  bool _loading = true;
  String _searchQuery = '';
  final TextEditingController _searchCtrl = TextEditingController();
  int _selectedView = 0; // 0 = Box Registry, 1 = Person Audit & Incident Risk Matrix
  String _statusFilter = 'active'; // Default filter is always 'active'
  String _auditSort = 'accidents'; // 'accidents', 'money', 'loss'

  // Show / hide by area (remembered on this PC).
  static const _pickAreaKey = 'donation_boxes_area';
  Set<String> _hiddenAreas = OfficeErpPickFilter.loadHidden(_pickAreaKey);
  static String _areaKey(String area) => area.trim().isEmpty ? '(no area)' : area.trim();

  // Selected rows (record panel on the right on wide screens).
  String? _selectedBoxId;
  String? _selectedPersonKey;
  static String _personKey(PersonBoxAuditSummary p) => '${p.personName}|${p.phone}';

  @override
  void initState() {
    super.initState();
    _loadBoxes();
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(DonationBoxesWidget old) {
    super.didUpdateWidget(old);
    if (old.branchId != widget.branchId) _loadBoxes();
  }

  List<DonationBox> get _filteredBoxes {
    final q = _searchQuery.trim().toLowerCase();
    List<DonationBox> list = _boxes;

    if (_statusFilter == 'active') {
      list = list.where((b) => b.status == 'active' && b.isActive).toList();
    } else if (_statusFilter == 'overdue') {
      list = list.where((b) => b.isOverdue).toList();
    } else if (_statusFilter == 'snatched') {
      list = list.where((b) => b.status == 'snatched').toList();
    } else if (_statusFilter == 'stolen') {
      list = list.where((b) => b.status == 'stolen').toList();
    } else if (_statusFilter == 'broken') {
      list = list.where((b) => b.status == 'broken').toList();
    } else if (_statusFilter == 'replaced') {
      list = list.where((b) => b.status == 'replaced' || b.replacedByBoxId != null).toList();
    }

    if (_hiddenAreas.isNotEmpty) {
      list = list.where((b) => !_hiddenAreas.contains(_areaKey(b.area))).toList();
    }

    if (q.isEmpty) return list;
    return list.where((b) {
      return b.boxNumber.toLowerCase().contains(q) ||
          b.holderName.toLowerCase().contains(q) ||
          b.holderPhone.toLowerCase().contains(q) ||
          b.holderAddress.toLowerCase().contains(q) ||
          b.area.toLowerCase().contains(q) ||
          b.notes.toLowerCase().contains(q) ||
          b.status.toLowerCase().contains(q) ||
          (b.policeReportNo?.toLowerCase().contains(q) ?? false);
    }).toList();
  }

  List<PersonBoxAuditSummary> get _filteredPersonSummaries {
    final all = DonationBoxStorage.getPersonAuditSummaries(widget.branchId);
    final q = _searchQuery.trim().toLowerCase();

    List<PersonBoxAuditSummary> list = all;
    if (q.isNotEmpty) {
      list = list.where((p) {
        return p.personName.toLowerCase().contains(q) ||
            p.phone.toLowerCase().contains(q) ||
            p.area.toLowerCase().contains(q);
      }).toList();
    }

    if (_auditSort == 'accidents') {
      list.sort((a, b) {
        final cmp = b.totalIncidents.compareTo(a.totalIncidents);
        if (cmp != 0) return cmp;
        return b.totalMoneyOutput.compareTo(a.totalMoneyOutput);
      });
    } else if (_auditSort == 'money') {
      list.sort((a, b) => b.totalMoneyOutput.compareTo(a.totalMoneyOutput));
    } else if (_auditSort == 'loss') {
      list.sort((a, b) => b.totalEstimatedCashLost.compareTo(a.totalEstimatedCashLost));
    }

    return list;
  }

  Future<void> _loadBoxes() async {
    setState(() => _loading = true);
    try {
      await DonationBoxStorage.init();
      final local = DonationBoxStorage.getBoxes(widget.branchId);
      if (local.isNotEmpty) {
        _boxes = local;
      } else if (widget.branchId.isNotEmpty && widget.branchId != 'all') {
        await DonationBoxStorage.downloadBoxes(widget.branchId);
        _boxes = DonationBoxStorage.getBoxes(widget.branchId);
      }
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _boxes = DonationBoxStorage.getBoxes(widget.branchId);
      _loading = false;
    });
  }

  void _refresh() {
    setState(() {
      _boxes = DonationBoxStorage.getBoxes(widget.branchId);
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;

    if (_loading) {
      return Center(
        child: CircularProgressIndicator(color: c.brand),
      );
    }

    final filteredBoxes = _filteredBoxes;
    final personSummaries = _selectedView == 1 ? _filteredPersonSummaries : const <PersonBoxAuditSummary>[];

    final activeCount = _boxes.where((b) => b.status == 'active' && b.isActive).length;
    final overdueCount = _boxes.where((b) => b.isOverdue).length;
    final snatchedCount = _boxes.where((b) => b.status == 'snatched').length;
    final stolenCount = _boxes.where((b) => b.status == 'stolen').length;
    final brokenCount = _boxes.where((b) => b.status == 'broken').length;
    final replacedCount = _boxes.where((b) => b.status == 'replaced' || b.replacedByBoxId != null).length;

    final wide = OfficeErp.wide(context);
    final currentYear = DateTime.now().year;
    final narrow = MediaQuery.sizeOf(context).width < 700;

    // ── Toolbar ────────────────────────────────────────────────────────────
    final areaCounts = <String, int>{};
    for (final b in _boxes) {
      areaCounts.update(_areaKey(b.area), (v) => v + 1, ifAbsent: () => 1);
    }
    final areaKeys = areaCounts.keys.toList()..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));

    final toolbar = OfficeErpToolbar(
      search: _searchCtrl,
      searchHint: _selectedView == 0
          ? 'Search boxes by number (e.g. B-01), holder name, phone...'
          : 'Search persons by name, phone, area...',
      onSearch: (val) => setState(() => _searchQuery = val),
      filters: [
        if (_selectedView == 0) ...[
          OfficeErpFilter<String>(
            label: 'Status',
            value: _statusFilter,
            width: 190,
            options: {
              'all': 'All (${_boxes.length})',
              'active': 'Active ($activeCount)',
              'overdue': 'Overdue ($overdueCount)',
              'snatched': 'Snatched ($snatchedCount)',
              'stolen': 'Stolen ($stolenCount)',
              'broken': 'Broken ($brokenCount)',
              'replaced': 'Replaced ($replacedCount)',
            },
            onChanged: (v) => setState(() {
              _statusFilter = v;
              _selectedBoxId = null;
            }),
          ),
          if (areaKeys.isNotEmpty)
            OfficeErpPickFilter(
              label: 'Area',
              width: 170,
              storageKey: _pickAreaKey,
              options: {for (final k in areaKeys) k: k},
              counts: areaCounts,
              hidden: _hiddenAreas,
              onChanged: (v) => setState(() => _hiddenAreas = v),
            ),
        ] else
          OfficeErpFilter<String>(
            label: 'Sort audit by',
            value: _auditSort,
            width: 280,
            options: const {
              'accidents': 'Most Accidents / Incidents First',
              'money': 'Highest Lifetime Money Output',
              'loss': 'Highest Cash Lost',
            },
            onChanged: (v) => setState(() => _auditSort = v),
          ),
      ],
      trailing: [
        // ── 12-Month Annual Report ──
        SizedBox(
          height: 38,
          child: OutlinedButton.icon(
            onPressed: () async {
              if (_boxes.isEmpty) {
                AppToast.showSnackBar(context,
                  const SnackBar(content: Text('No donation boxes to export')),
                );
                return;
              }
              await DonationBoxStorage.exportAllBoxesYearlyReport(
                branchId: widget.branchId,
                branchName: widget.branchName,
                year: currentYear,
              );
            },
            icon: const Icon(Icons.table_chart_rounded, size: 16),
            label: Text(narrow ? '12M Report' : 'Annual Excel ($currentYear)'),
          ),
        ),
        SizedBox(
          height: 38,
          child: FilledButton.icon(
            onPressed: _showRegisterBoxDialog,
            icon: const Icon(Icons.add_rounded, size: 16),
            label: const Text('Register Box'),
          ),
        ),
      ],
    );

    final tabsAndToolbar = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        OfficeErpTabs(
          labels: [narrow ? 'Registry' : 'Box Registry', narrow ? 'Person Audit' : 'Person Audit & Risk Matrix'],
          icons: const [Icons.inventory_2_rounded, Icons.analytics_rounded],
          counts: [_boxes.length, null],
          selected: _selectedView,
          onChanged: (i) => setState(() => _selectedView = i),
        ),
        Divider(height: 1, color: c.border),
        const SizedBox(height: Gsp.sp2),
        toolbar,
      ],
    );

    // ── Body ───────────────────────────────────────────────────────────────
    final Widget master;
    Widget? detail;
    if (_selectedView == 0) {
      DonationBox? selected;
      if (_selectedBoxId != null) {
        for (final b in filteredBoxes) {
          if (b.id == _selectedBoxId) {
            selected = b;
            break;
          }
        }
      }
      master = OfficeErpCard(
        title: 'Registered Boxes',
        subtitle: '${filteredBoxes.length} of ${_boxes.length} boxes',
        toolbar: tabsAndToolbar,
        child: _boxesTable(context, filteredBoxes, selected, wide),
      );
      if (wide && selected != null) {
        final box = selected;
        detail = _BoxDetailPanel(
          key: ValueKey('${box.id}|${box.status}|${box.lastOpenedDate}|${box.lastOpenedAmount}|${box.replacedByBoxId}'),
          box: box,
          branchId: widget.branchId,
          username: widget.username,
          onClose: () => setState(() => _selectedBoxId = null),
          onOpenBox: () => _showOpenBoxDialog(box),
          onEditBox: () => _showEditBoxDialog(box),
          onReportIncident: () => _showReportIncidentDialog(box),
          onAssignReplacement: () => _showAssignReplacementBoxDialog(box),
          onRefresh: _refresh,
        );
      }
    } else {
      PersonBoxAuditSummary? selected;
      if (_selectedPersonKey != null) {
        for (final p in personSummaries) {
          if (_personKey(p) == _selectedPersonKey) {
            selected = p;
            break;
          }
        }
      }
      master = OfficeErpCard(
        title: 'Person Risk & Output Matrix',
        subtitle: '${personSummaries.length} person${personSummaries.length == 1 ? '' : 's'} tracked',
        toolbar: tabsAndToolbar,
        child: _personsTable(context, personSummaries, selected, wide),
      );
      if (wide && selected != null) {
        detail = _personPanel(selected, onClose: () => setState(() => _selectedPersonKey = null));
      }
    }

    final fmt = NumberFormat('#,##0');
    final incidentsCount = _boxes.where((b) => b.isCompromised).length;
    final totalCollected = DonationBoxStorage.getOpenings(widget.branchId).fold<double>(0, (sum, o) => sum + o.amount);

    return OfficeErpOuterHeader(
      child: OfficeErpPage(
        title: 'Donation Boxes',
        stats: OfficeErpStatStrip([
          OfficeErpStat(
            label: 'Active Boxes',
            value: '$activeCount',
            caption: 'Deployed in field',
            icon: Icons.inventory_2_rounded,
            onTap: () => setState(() {
              _selectedView = 0;
              _statusFilter = 'active';
            }),
          ),
          OfficeErpStat(
            label: 'Overdue (30d+)',
            value: '$overdueCount',
            caption: overdueCount > 0 ? '$overdueCount urgent' : 'All clear',
            icon: Icons.warning_amber_rounded,
            color: overdueCount > 0 ? c.danger : c.textSecondary,
            onTap: () => setState(() {
              _selectedView = 0;
              _statusFilter = 'overdue';
            }),
          ),
          OfficeErpStat(
            label: 'Total Collected',
            value: 'PKR ${fmt.format(totalCollected)}',
            caption: 'All time',
            icon: Icons.payments_rounded,
            color: c.textSecondary,
          ),
          OfficeErpStat(
            label: 'Incidents / Risk',
            value: '$incidentsCount',
            caption: incidentsCount > 0 ? 'Alert' : 'Normal',
            icon: Icons.report_problem_rounded,
            color: incidentsCount > 0 ? c.danger : c.textSecondary,
          ),
        ]),
        child: OfficeErpMasterDetail(master: master, detail: detail),
      ),
    );
  }

  // ── Box registry table ────────────────────────────────────────────────────
  Widget _boxesTable(BuildContext context, List<DonationBox> boxes, DonationBox? selected, bool wide) {
    final c = context.comfort;
    final fmt = NumberFormat('#,##0');
    return OfficeErpTable<DonationBox>(
      rows: boxes,
      rowKey: (b) => b.id,
      selectedKey: selected?.id,
      minWidth: 700,
      pageSizes: const [50, 100, 200],
      empty: _boxes.isEmpty ? _buildEmptyState() : _buildNoSearchResults(),
      onRowTap: (b) {
        if (wide) {
          setState(() => _selectedBoxId = b.id == _selectedBoxId ? null : b.id);
        } else {
          _showBoxSheet(b);
        }
      },
      columns: [
        OfficeErpColumn(
          label: 'Box #',
          width: 100,
          sortValue: (b) => b.boxNumber.toLowerCase(),
          cell: (b) => OfficeErpCell.mono(context, b.boxNumber),
        ),
        OfficeErpColumn(
          label: 'Holder',
          flex: 4,
          sortValue: (b) => b.holderName.toLowerCase(),
          cell: (b) => OfficeErpCell.primary(context, b.holderName, sub: b.holderPhone),
        ),
        OfficeErpColumn(
          label: 'Area',
          flex: 2,
          sortValue: (b) => b.area.toLowerCase(),
          cell: (b) => OfficeErpCell.text(context, b.area),
        ),
        OfficeErpColumn(
          label: 'Address',
          flex: 3,
          hideBelow: 1000,
          sortValue: (b) => b.holderAddress.toLowerCase(),
          cell: (b) => OfficeErpCell.text(context, b.holderAddress, muted: true),
        ),
        OfficeErpColumn(
          label: 'Status',
          flex: 2,
          sortValue: (b) => _boxStatus(context, b).$1,
          cell: (b) => Row(mainAxisSize: MainAxisSize.min, children: [
            Flexible(child: _boxStatusChip(context, b)),
            if (b.replacementForBoxId != null)
              Padding(
                padding: const EdgeInsetsDirectional.only(start: Gsp.sp1),
                child: Tooltip(
                  message: 'Replaces ${b.replacementForBoxId}',
                  child: Icon(Icons.sync_alt_rounded, size: 14, color: c.textMuted),
                ),
              ),
          ]),
        ),
        OfficeErpColumn(
          label: 'Last opened',
          flex: 2,
          hideBelow: 820,
          sortValue: (b) => b.lastOpenedDate ?? '',
          cell: (b) => OfficeErpCell.text(context, b.lastOpenedDate ?? 'Never', muted: b.lastOpenedDate == null),
        ),
        OfficeErpColumn(
          label: 'Last amount',
          flex: 2,
          numeric: true,
          sortValue: (b) => b.lastOpenedAmount ?? 0,
          cell: (b) => OfficeErpCell.mono(context, b.lastOpenedAmount != null ? 'PKR ${fmt.format(b.lastOpenedAmount)}' : ''),
        ),
      ],
    );
  }

  void _showBoxSheet(DonationBox box) {
    OfficeErp.showDetail(context, (sheetCtx) {
      void closeThen(VoidCallback action) {
        Navigator.pop(sheetCtx);
        action();
      }

      return _BoxDetailPanel(
        box: box,
        branchId: widget.branchId,
        username: widget.username,
        onClose: () => Navigator.pop(sheetCtx),
        onOpenBox: () => closeThen(() => _showOpenBoxDialog(box)),
        onEditBox: () => closeThen(() => _showEditBoxDialog(box)),
        onReportIncident: () => closeThen(() => _showReportIncidentDialog(box)),
        onAssignReplacement: () => closeThen(() => _showAssignReplacementBoxDialog(box)),
        onRefresh: _refresh,
      );
    });
  }

  // ── Person audit table ────────────────────────────────────────────────────
  (String, Color, IconData) _risk(PersonBoxAuditSummary s) {
    final c = context.comfort;
    if (s.totalIncidents >= 2) return ('High Accident Risk (${s.totalIncidents} Incidents)', c.danger, Icons.warning_rounded);
    if (s.totalIncidents == 1) return ('Incident Reported (1 Accident)', c.warning, Icons.warning_amber_rounded);
    if (s.totalMoneyOutput > 50000) return ('Top Output / Trusted', c.success, Icons.verified_rounded);
    return ('Normal / Stable', c.textSecondary, Icons.check_circle_outline_rounded);
  }

  Widget _personsTable(BuildContext context, List<PersonBoxAuditSummary> people, PersonBoxAuditSummary? selected, bool wide) {
    final c = context.comfort;
    final fmt = NumberFormat('#,##0');
    return OfficeErpTable<PersonBoxAuditSummary>(
      rows: people,
      rowKey: _personKey,
      selectedKey: selected == null ? null : _personKey(selected),
      minWidth: 760,
      pageSizes: const [50, 100, 200],
      empty: Center(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.person_search_rounded, size: 40, color: c.textMuted),
          const SizedBox(height: Gsp.sp3),
          Text('No person audit data available', style: GText.body2Bold(c.textSecondary)),
        ]),
      ),
      onRowTap: (p) {
        if (wide) {
          setState(() => _selectedPersonKey = _personKey(p) == _selectedPersonKey ? null : _personKey(p));
        } else {
          OfficeErp.showDetail(context, (sheetCtx) => _personPanel(p, onClose: () => Navigator.pop(sheetCtx), sheetCtx: sheetCtx));
        }
      },
      columns: [
        OfficeErpColumn(
          label: 'Person',
          flex: 4,
          sortValue: (p) => p.personName.toLowerCase(),
          cell: (p) => OfficeErpCell.primary(context, p.personName, sub: p.phone),
        ),
        OfficeErpColumn(
          label: 'Area',
          flex: 2,
          hideBelow: 900,
          sortValue: (p) => p.area.toLowerCase(),
          cell: (p) => OfficeErpCell.text(context, p.area, muted: true),
        ),
        OfficeErpColumn(
          label: 'Risk',
          flex: 3,
          sortValue: (p) => p.totalIncidents,
          cell: (p) {
            final (label, tone, icon) = _risk(p);
            return OfficeErpChip(label, color: tone, icon: icon);
          },
        ),
        OfficeErpColumn(
          label: 'Money output',
          flex: 2,
          numeric: true,
          sortValue: (p) => p.totalMoneyOutput,
          cell: (p) => OfficeErpCell.mono(context, 'PKR ${fmt.format(p.totalMoneyOutput)}'),
        ),
        OfficeErpColumn(
          label: 'Collections',
          width: 96,
          numeric: true,
          hideBelow: 1000,
          sortValue: (p) => p.totalOpeningsCount,
          cell: (p) => OfficeErpCell.mono(context, '${p.totalOpeningsCount}'),
        ),
        OfficeErpColumn(
          label: 'Accidents',
          width: 90,
          numeric: true,
          sortValue: (p) => p.totalIncidents,
          cell: (p) => OfficeErpCell.mono(context, '${p.totalIncidents}', color: p.totalIncidents > 0 ? c.danger : null),
        ),
        OfficeErpColumn(
          label: 'Cash lost',
          flex: 2,
          numeric: true,
          hideBelow: 1100,
          sortValue: (p) => p.totalEstimatedCashLost,
          cell: (p) => OfficeErpCell.mono(context, p.totalEstimatedCashLost > 0 ? 'PKR ${fmt.format(p.totalEstimatedCashLost)}' : ''),
        ),
        OfficeErpColumn(
          label: 'Boxes',
          flex: 2,
          hideBelow: 1200,
          sortValue: (p) => p.totalBoxesAssigned,
          cell: (p) => OfficeErpCell.text(context, '${p.totalBoxesAssigned} · ${p.activeBoxesCount} active', muted: true),
        ),
      ],
    );
  }

  /// Person record panel: figures, incidents and the boxes this person holds,
  /// each with its old actions (Open, Incident, Replace, View Box Details).
  Widget _personPanel(PersonBoxAuditSummary s, {VoidCallback? onClose, BuildContext? sheetCtx}) {
    final c = context.comfort;
    final fmt = NumberFormat('#,##0');
    final (riskLabel, riskTone, riskIcon) = _risk(s);

    // From a bottom sheet, close it first (the old card's buttons opened the
    // dialogs straight from the list).
    void run(VoidCallback action) {
      if (sheetCtx != null) Navigator.pop(sheetCtx);
      action();
    }

    return OfficeErpDetailPanel(
      title: s.personName,
      subtitle: [if (s.phone.isNotEmpty) s.phone, if (s.area.isNotEmpty) s.area].join(' · '),
      onClose: onClose,
      leading: Container(
        width: 36,
        height: 36,
        alignment: Alignment.center,
        decoration: BoxDecoration(color: riskTone.withValues(alpha: 0.12), borderRadius: OfficeErp.radius),
        child: Icon(riskIcon, size: 18, color: riskTone),
      ),
      chips: [OfficeErpChip(riskLabel, color: riskTone)],
      children: [
        OfficeErpFacts(title: 'Output & risk', facts: [
          ('Total money output', 'PKR ${fmt.format(s.totalMoneyOutput)} (${s.totalOpeningsCount} collections)'),
          (
            'Total accidents',
            s.totalIncidents > 0
                ? '${s.totalIncidents} Accidents — ${[
                    if (s.snatchedCount > 0) '${s.snatchedCount} Snatched',
                    if (s.stolenCount > 0) '${s.stolenCount} Stolen',
                    if (s.brokenCount > 0) '${s.brokenCount} Broken',
                  ].join(' • ')}'
                : '0 incidents logged'
          ),
          ('Boxes held', '${s.totalBoxesAssigned} Total · ${s.activeBoxesCount} Active • ${s.compromisedBoxesCount} Lost/Broken'),
          if (s.totalEstimatedCashLost > 0) ('Estimated cash lost', 'PKR ${fmt.format(s.totalEstimatedCashLost)}'),
        ]),
        Padding(
          padding: const EdgeInsets.only(top: Gsp.sp4, bottom: Gsp.sp2),
          child: Text('BOXES ASSIGNED TO THIS PERSON (${s.boxes.length})', style: GText.overline(c.textMuted)),
        ),
        Container(
          decoration: BoxDecoration(borderRadius: OfficeErp.radius, border: Border.all(color: c.border)),
          child: Column(children: [
            for (final (i, box) in s.boxes.indexed)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3, vertical: Gsp.sp2),
                decoration: BoxDecoration(border: i == 0 ? null : Border(top: BorderSide(color: c.border))),
                child: Row(children: [
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Row(children: [
                        Text(box.boxNumber, style: _tabular(GText.label(c.textPrimary))),
                        const SizedBox(width: Gsp.sp2),
                        Flexible(child: _boxStatusChip(context, box)),
                      ]),
                      if (box.replacementForBoxId != null)
                        Text('Replaces ${box.replacementForBoxId}', style: GText.caption(c.textMuted)),
                    ]),
                  ),
                  if (box.isCompromised && box.replacedByBoxId == null)
                    TextButton.icon(
                      onPressed: () => run(() => _showAssignReplacementBoxDialog(box)),
                      icon: const Icon(Icons.sync_alt_rounded, size: 14),
                      label: const Text('Replace'),
                    )
                  else if (box.isActive) ...[
                    IconButton(
                      tooltip: 'Incident',
                      visualDensity: VisualDensity.compact,
                      onPressed: () => run(() => _showReportIncidentDialog(box)),
                      icon: Icon(Icons.report_problem_outlined, size: 16, color: c.danger),
                    ),
                    TextButton(
                      onPressed: () => run(() => _showOpenBoxDialog(box)),
                      child: const Text('Open'),
                    ),
                  ],
                  IconButton(
                    onPressed: () => run(() => _showBoxDetail(box)),
                    icon: Icon(Icons.visibility_outlined, size: 16, color: c.textSecondary),
                    tooltip: 'View Box Details',
                    visualDensity: VisualDensity.compact,
                  ),
                ]),
              ),
          ]),
        ),
      ],
    );
  }

  Widget _buildNoSearchResults() {
    final c = context.comfort;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(Gsp.sp5),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.search_off_rounded, size: 40, color: c.textMuted),
            const SizedBox(height: Gsp.sp3),
            Text(
              _searchQuery.isNotEmpty ? 'No results matching "$_searchQuery"' : 'No boxes in this view',
              style: GText.body2Bold(c.textSecondary),
            ),
            const SizedBox(height: Gsp.sp2),
            TextButton(
              onPressed: () {
                _searchCtrl.clear();
                setState(() => _searchQuery = '');
              },
              child: const Text('Clear Search'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildIncidentTypeChip(String type, String label, Color color, String selected, Function(String) onSelect) {
    final isSelected = selected == type;
    final c = context.comfort;
    return Expanded(
      child: Material(
        color: isSelected ? color.withValues(alpha: 0.14) : c.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(8),
          side: BorderSide(color: isSelected ? color : c.border, width: isSelected ? 1.5 : 1),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => onSelect(type),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 10),
            child: Center(
              child: Text(
                label,
                style: GText.label(isSelected ? color : c.textSecondary),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildEmptyState() {
    final c = context.comfort;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(Gsp.sp5),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const GEmptyIllustration(
              GEmptyIllustrationKind.finance,
              size: 140,
              fallbackIcon: Icons.inventory_2_rounded,
            ),
            const SizedBox(height: Gsp.sp4),
            Text('No Donation Boxes', style: GText.body1Bold(c.textPrimary)),
            const SizedBox(height: Gsp.sp2),
            Text(
              'Register your first donation box to start tracking collections.',
              textAlign: TextAlign.center,
              style: GText.body2(c.textSecondary),
            ),
            const SizedBox(height: Gsp.sp4),
            FilledButton.icon(
              onPressed: _showRegisterBoxDialog,
              icon: const Icon(Icons.add_rounded, size: 18),
              label: const Text('Register Box'),
            ),
          ],
        ),
      ),
    );
  }

  // ══════════════════════════════════════════════════════════════════════════
  // DIALOGS
  // ══════════════════════════════════════════════════════════════════════════

  void _showRegisterBoxDialog() {
    final numberCtrl = TextEditingController();
    final nameCtrl = TextEditingController();
    final phoneCtrl = TextEditingController();
    final areaCtrl = TextEditingController();
    final addressCtrl = TextEditingController();
    final notesCtrl = TextEditingController();

    final numberFocus = FocusNode();
    final nameFocus = FocusNode();
    final phoneFocus = FocusNode();
    final areaFocus = FocusNode();
    final addressFocus = FocusNode();
    final notesFocus = FocusNode();

    showDialog(
      context: context,
      barrierDismissible: true,
      builder: (ctx) {
        final t = RoleThemeScope.dataOf(ctx);
        final c = ctx.comfort;
        return Dialog(
          insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 480),
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: SingleChildScrollView(
                keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                physics: const ClampingScrollPhysics(),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _BoxDialogHeader(
                      icon: Icons.add_box_rounded,
                      tone: c.brand,
                      title: 'Register New Box',
                      subtitle: 'Assign box number and holder details',
                    ),
                    const SizedBox(height: 20),
                    _DialogField(
                      label: 'Box Number * (Enter Manually)',
                      controller: numberCtrl,
                      focusNode: numberFocus,
                      autofocus: true,
                      textInputAction: TextInputAction.next,
                      onFieldSubmitted: (_) => FocusScope.of(ctx).requestFocus(nameFocus),
                      hint: 'e.g. BOX-045',
                      t: t,
                    ),
                    const SizedBox(height: 12),
                    _DialogField(
                      label: 'Holder Name *',
                      controller: nameCtrl,
                      focusNode: nameFocus,
                      textInputAction: TextInputAction.next,
                      onFieldSubmitted: (_) => FocusScope.of(ctx).requestFocus(phoneFocus),
                      hint: 'Person who keeps the box',
                      t: t,
                    ),
                    const SizedBox(height: 12),
                    _DialogField(
                      label: 'Phone',
                      controller: phoneCtrl,
                      focusNode: phoneFocus,
                      textInputAction: TextInputAction.next,
                      onFieldSubmitted: (_) => FocusScope.of(ctx).requestFocus(areaFocus),
                      hint: '03xx-xxxxxxx',
                      t: t,
                      keyboardType: TextInputType.phone,
                    ),
                    const SizedBox(height: 12),
                    _DialogField(
                      label: 'Area / Zone',
                      controller: areaCtrl,
                      focusNode: areaFocus,
                      textInputAction: TextInputAction.next,
                      onFieldSubmitted: (_) => FocusScope.of(ctx).requestFocus(addressFocus),
                      hint: 'e.g. Sector F-7, Main Bazar, Saddar',
                      t: t,
                    ),
                    const SizedBox(height: 12),
                    _DialogField(
                      label: 'Address',
                      controller: addressCtrl,
                      focusNode: addressFocus,
                      textInputAction: TextInputAction.next,
                      onFieldSubmitted: (_) => FocusScope.of(ctx).requestFocus(notesFocus),
                      hint: 'Shop / House address',
                      t: t,
                      maxLines: 2,
                    ),
                    const SizedBox(height: 12),
                    _DialogField(
                      label: 'Notes',
                      controller: notesCtrl,
                      focusNode: notesFocus,
                      textInputAction: TextInputAction.done,
                      hint: 'Optional notes',
                      t: t,
                      maxLines: 2,
                    ),
                    const SizedBox(height: 24),
                    _BoxDialogActions(
                      onCancel: () => Navigator.pop(ctx),
                      primaryLabel: 'Register',
                      onPrimary: () async {
                              final boxNum = numberCtrl.text.trim().toUpperCase();
                              if (boxNum.isEmpty) {
                                AppToast.showSnackBar(ctx, 
                                  SnackBar(content: const Text('Box number is required'), backgroundColor: context.comfort.danger),
                                );
                                return;
                              }
                              if (nameCtrl.text.trim().isEmpty) {
                                AppToast.showSnackBar(ctx, 
                                  SnackBar(content: const Text('Holder name is required'), backgroundColor: context.comfort.danger),
                                );
                                return;
                              }
                              if (DonationBoxStorage.isBoxNumberTaken(boxNum)) {
                                AppToast.showSnackBar(ctx, 
                                  SnackBar(
                                    content: Text('Box number "$boxNum" has already been assigned in the past. Box numbers can never be reused.'),
                                    backgroundColor: context.comfort.danger,
                                  ),
                                );
                                return;
                              }
                              final box = DonationBoxStorage.createBox(
                                boxNumber: boxNum,
                                holderName: nameCtrl.text.trim(),
                                holderPhone: phoneCtrl.text.trim(),
                                area: areaCtrl.text.trim(),
                                holderAddress: addressCtrl.text.trim(),
                                branchId: widget.branchId,
                                branchName: widget.branchName,
                                notes: notesCtrl.text.trim(),
                              );
                              await DonationBoxStorage.saveBox(box);
                              if (ctx.mounted) Navigator.pop(ctx);
                              _refresh();
                              if (mounted) {
                                AppToast.showSnackBar(context, 
                                  SnackBar(content: Text('Box ${box.boxNumber} registered'), backgroundColor: context.comfort.success),
                                );
                              }
                            },
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  void _showEditBoxDialog(DonationBox box) {
    final numberCtrl = TextEditingController(text: box.boxNumber);
    final nameCtrl = TextEditingController(text: box.holderName);
    final phoneCtrl = TextEditingController(text: box.holderPhone);
    final areaCtrl = TextEditingController(text: box.area);
    final addressCtrl = TextEditingController(text: box.holderAddress);
    final notesCtrl = TextEditingController(text: box.notes);
    final reasonCtrl = TextEditingController();
    bool isActive = box.isActive;

    final numberFocus = FocusNode();
    final nameFocus = FocusNode();
    final phoneFocus = FocusNode();
    final areaFocus = FocusNode();
    final addressFocus = FocusNode();
    final notesFocus = FocusNode();
    final reasonFocus = FocusNode();

    showDialog(
      context: context,
      barrierDismissible: true,
      builder: (ctx) {
        final t = RoleThemeScope.dataOf(ctx);
        return StatefulBuilder(
          builder: (ctx, setDialogState) {
            final c = ctx.comfort;
            return Dialog(
              insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 480),
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: SingleChildScrollView(
                    keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                    physics: const ClampingScrollPhysics(),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _BoxDialogHeader(
                          icon: Icons.edit_note_rounded,
                          tone: c.info,
                          title: 'Edit Box ${box.boxNumber}',
                          subtitle: 'Updates are tracked in the global audit trail',
                        ),
                        const SizedBox(height: 20),
                        _DialogField(
                          label: 'Box Number',
                          controller: numberCtrl,
                          focusNode: numberFocus,
                          textInputAction: TextInputAction.next,
                          onFieldSubmitted: (_) => FocusScope.of(ctx).requestFocus(nameFocus),
                          hint: 'BOX-001',
                          t: t,
                        ),
                        const SizedBox(height: 12),
                        _DialogField(
                          label: 'Holder Name *',
                          controller: nameCtrl,
                          focusNode: nameFocus,
                          textInputAction: TextInputAction.next,
                          onFieldSubmitted: (_) => FocusScope.of(ctx).requestFocus(phoneFocus),
                          hint: 'Person who keeps the box',
                          t: t,
                        ),
                        const SizedBox(height: 12),
                        _DialogField(
                          label: 'Phone',
                          controller: phoneCtrl,
                          focusNode: phoneFocus,
                          textInputAction: TextInputAction.next,
                          onFieldSubmitted: (_) => FocusScope.of(ctx).requestFocus(areaFocus),
                          hint: '03xx-xxxxxxx',
                          t: t,
                          keyboardType: TextInputType.phone,
                        ),
                        const SizedBox(height: 12),
                        _DialogField(
                          label: 'Area / Zone',
                          controller: areaCtrl,
                          focusNode: areaFocus,
                          textInputAction: TextInputAction.next,
                          onFieldSubmitted: (_) => FocusScope.of(ctx).requestFocus(addressFocus),
                          hint: 'e.g. Sector F-7, Main Bazar',
                          t: t,
                        ),
                        const SizedBox(height: 12),
                        _DialogField(
                          label: 'Address',
                          controller: addressCtrl,
                          focusNode: addressFocus,
                          textInputAction: TextInputAction.next,
                          onFieldSubmitted: (_) => FocusScope.of(ctx).requestFocus(notesFocus),
                          hint: 'Shop / House address',
                          t: t,
                          maxLines: 2,
                        ),
                        const SizedBox(height: 12),
                        _DialogField(
                          label: 'Notes',
                          controller: notesCtrl,
                          focusNode: notesFocus,
                          textInputAction: TextInputAction.next,
                          onFieldSubmitted: (_) => FocusScope.of(ctx).requestFocus(reasonFocus),
                          hint: 'Optional notes',
                          t: t,
                          maxLines: 2,
                        ),
                        const SizedBox(height: 12),
                        // Active Status Switch
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                          decoration: BoxDecoration(
                            color: c.surfaceSunken,
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: c.border),
                          ),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text('Active Status', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: c.textPrimary)),
                                    Text(isActive ? 'Box is currently active & deployed' : 'Box is retired / disabled', style: TextStyle(fontSize: 11, color: c.textSecondary)),
                                  ],
                                ),
                              ),
                              Switch(
                                value: isActive,
                                onChanged: (v) => setDialogState(() => isActive = v),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 12),
                        // Audit Reason field
                        _DialogField(
                          label: 'Reason for Edit * (Required for Audit)',
                          controller: reasonCtrl,
                          focusNode: reasonFocus,
                          textInputAction: TextInputAction.done,
                          hint: 'e.g. Changed box holder phone number',
                          t: t,
                        ),
                        const SizedBox(height: 24),
                        _BoxDialogActions(
                          onCancel: () => Navigator.pop(ctx),
                          primaryLabel: 'Save Changes',
                          onPrimary: () async {
                                  final cleanNum = numberCtrl.text.trim().toUpperCase();
                                  if (cleanNum.isEmpty) {
                                    AppToast.showSnackBar(ctx, 
                                      SnackBar(content: const Text('Box number cannot be empty'), backgroundColor: context.comfort.danger),
                                    );
                                    return;
                                  }
                                  if (cleanNum != box.boxNumber.toUpperCase() && DonationBoxStorage.isBoxNumberTaken(cleanNum, excludeBoxId: box.id)) {
                                    AppToast.showSnackBar(ctx, 
                                      SnackBar(
                                        content: Text('Box number "$cleanNum" has already been assigned in the past. Box numbers can never be reused.'),
                                        backgroundColor: context.comfort.danger,
                                      ),
                                    );
                                    return;
                                  }
                                  if (nameCtrl.text.trim().isEmpty) {
                                    AppToast.showSnackBar(ctx, 
                                      SnackBar(content: const Text('Holder name is required'), backgroundColor: context.comfort.danger),
                                    );
                                    return;
                                  }
                                  if (reasonCtrl.text.trim().isEmpty) {
                                    AppToast.showSnackBar(ctx, 
                                      SnackBar(content: const Text('Please provide a reason for editing for audit trail'), backgroundColor: context.comfort.danger),
                                    );
                                    return;
                                  }

                                  final updated = box.copyWith(
                                    boxNumber: cleanNum,
                                    holderName: nameCtrl.text.trim(),
                                    holderPhone: phoneCtrl.text.trim(),
                                    area: areaCtrl.text.trim(),
                                    holderAddress: addressCtrl.text.trim(),
                                    isActive: isActive,
                                    notes: notesCtrl.text.trim(),
                                    syncStatus: 'pending',
                                  );

                                  await DonationBoxStorage.updateBox(updated);

                                  // Record to global audit trail
                                  try {
                                    await DonationsLocalStorage.enqueueAuditLog(
                                      branchId: box.branchId,
                                      collection: 'donation_boxes',
                                      documentId: box.id,
                                      action: 'update',
                                      userId: widget.username,
                                      username: widget.username,
                                      oldData: box.toMap(),
                                      newData: updated.toMap(),
                                      reason: reasonCtrl.text.trim(),
                                    );
                                  } catch (auditErr) {
                                    debugPrint('[DonationBoxes] Failed to log audit: $auditErr');
                                  }

                                  if (ctx.mounted) Navigator.pop(ctx);
                                  _refresh();
                                  if (mounted) {
                                    AppToast.showSnackBar(context, 
                                      SnackBar(content: Text('Box ${updated.boxNumber} updated successfully'), backgroundColor: context.comfort.success),
                                    );
                                  }
                                },
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }

  void _showOpenBoxDialog(DonationBox box) {
    final amountCtrl = TextEditingController();
    final receiptNoCtrl = TextEditingController();
    final notesCtrl = TextEditingController();
    DateTime selectedDate = DateTime.now();
    bool saving = false; // a double click recorded two openings + two donations

    showDialog(
      context: context,
      builder: (ctx) {
        final t = RoleThemeScope.dataOf(ctx);
        return StatefulBuilder(
          builder: (ctx, setDialogState) {
            final c = ctx.comfort;
            return Dialog(
              insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 420),
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _BoxDialogHeader(
                        icon: Icons.lock_open_rounded,
                        tone: c.success,
                        title: 'Open Box',
                        subtitle: box.boxNumber,
                      ),
                      const SizedBox(height: 20),
                      // Date picker
                      Text('Date', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: c.textSecondary)),
                      const SizedBox(height: 6),
                      InkWell(
                        onTap: () async {
                          final picked = await showGmwfDatePicker(
                            context: ctx,
                            initialDate: selectedDate,
                            firstDate: DateTime(2020),
                            lastDate: DateTime.now(),
                          );
                          if (picked != null) {
                            setDialogState(() => selectedDate = picked);
                          }
                        },
                        borderRadius: BorderRadius.circular(10),
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                          decoration: BoxDecoration(
                            color: c.surfaceSunken,
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: c.border),
                          ),
                          child: Row(
                            children: [
                              Icon(Icons.calendar_today_rounded, size: 16, color: c.brand),
                              const SizedBox(width: 10),
                              Text(
                                DateFormat('dd-MM-yyyy').format(selectedDate),
                                style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: c.textPrimary),
                              ),
                              const Spacer(),
                              Icon(Icons.edit_rounded, size: 14, color: c.textMuted),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(height: 14),
                      _DialogField(label: 'Amount (PKR) *', controller: amountCtrl, hint: '0', t: t, keyboardType: TextInputType.number),
                      const SizedBox(height: 14),
                      _DialogField(label: 'Physical / Paper Receipt # (Optional)', controller: receiptNoCtrl, hint: 'e.g. R-10492', t: t),
                      const SizedBox(height: 14),
                      _DialogField(label: 'Notes', controller: notesCtrl, hint: 'Optional', t: t),
                      const SizedBox(height: 24),
                      _BoxDialogActions(
                        onCancel: () => Navigator.pop(ctx),
                        primaryLabel: 'Record Opening',
                        onPrimary: () async {
                                if (saving) return;
                                if (selectedDate.isAfter(DateTime.now())) {
                                  AppToast.showSnackBar(ctx, 
                                    SnackBar(content: const Text('Cannot record donation box openings for future dates'), backgroundColor: context.comfort.danger),
                                  );
                                  return;
                                }
                                final amt = double.tryParse(amountCtrl.text.trim().replaceAll(',', ''));
                                if (amt == null || amt < 0) {
                                  AppToast.showSnackBar(ctx, 
                                    SnackBar(content: const Text('Enter a valid amount'), backgroundColor: context.comfort.danger),
                                  );
                                  return;
                                }
                                saving = true;
                                final receiptNo = receiptNoCtrl.text.trim();
                                final opening = DonationBoxStorage.createOpening(
                                  boxId: box.id,
                                  boxNumber: box.boxNumber,
                                  openDate: DateFormat('yyyy-MM-dd').format(selectedDate),
                                  amount: amt,
                                  collectedBy: widget.username,
                                  branchId: widget.branchId,
                                  branchName: widget.branchName,
                                  notes: notesCtrl.text.trim(),
                                  physicalReceiptNo: receiptNo.isNotEmpty ? receiptNo : null,
                                );
                                await DonationBoxStorage.saveOpening(opening);

                                // Also record into master Donations collection
                                try {
                                  await DonationsLocalStorage.saveDonation(
                                    branchId: widget.branchId,
                                    data: {
                                      'donorName': 'Box ${box.boxNumber} (${box.holderName})',
                                      'phone': box.holderPhone,
                                      'donorId': box.id,
                                      'isAnonymous': false,
                                      'isBoxDonation': true,
                                      'boxId': box.id,
                                      'boxNumber': box.boxNumber,
                                      'amount': amt,
                                      'categoryId': 'gmwf',
                                      'gmwfSubCategoryId': 'dasterkhwaan',
                                      'subtypeId': 'sadqaAtyaat',
                                      'entryType': 'cash',
                                      'paymentMethod': 'Cash',
                                      'notes': notesCtrl.text.trim().isNotEmpty
                                          ? 'Donation Box ${box.boxNumber} Opening: ${notesCtrl.text.trim()}'
                                          : 'Donation Box ${box.boxNumber} Opening',
                                      'recordedBy': widget.username,
                                      'recordedByRole': widget.role.name,
                                      'status': widget.role.canMarkReceived ? DonationStatus.received : DonationStatus.pending,
                                      'date': DateFormat('yyyy-MM-dd').format(selectedDate),
                                      'timestamp': DateTime(
                                        selectedDate.year,
                                        selectedDate.month,
                                        selectedDate.day,
                                        DateTime.now().hour,
                                        DateTime.now().minute,
                                        DateTime.now().second,
                                      ).toIso8601String(),
                                      if (receiptNo.isNotEmpty) 'bookReceiptNo': receiptNo,
                                      'branchName': widget.branchName,
                                    },
                                  );
                                } catch (err) {
                                  debugPrint('[DonationBoxesScreen] Failed to save donation receipt for box: $err');
                                }

                                if (ctx.mounted) Navigator.pop(ctx);
                                _refresh();
                                if (mounted) {
                                  AppToast.showSnackBar(context, 
                                    SnackBar(
                                      content: Text('Box ${box.boxNumber} opened — PKR ${NumberFormat('#,##0').format(amt)}'),
                                      backgroundColor: context.comfort.success,
                                    ),
                                  );
                                }
                              },
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }

  void _showReportIncidentDialog(DonationBox box) {
    String incidentType = 'snatched'; // 'snatched', 'stolen', 'broken'
    DateTime incidentDate = DateTime.now();
    final reporterCtrl = TextEditingController(text: widget.username);
    final policeCtrl = TextEditingController();
    final lossCtrl = TextEditingController();
    final notesCtrl = TextEditingController();
    bool immediatelyReplace = true;

    showDialog(
      context: context,
      builder: (ctx) {
        final t = RoleThemeScope.dataOf(ctx);
        return StatefulBuilder(
          builder: (ctx, setDialogState) {
            final c = ctx.comfort;
            return Dialog(
              insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 480),
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _BoxDialogHeader(
                          icon: Icons.report_problem_rounded,
                          tone: c.danger,
                          title: 'Report Box Incident',
                          subtitle: '${box.boxNumber} • ${box.holderName}',
                          trailing: IconButton(
                            onPressed: () => Navigator.pop(ctx),
                            icon: Icon(Icons.close_rounded, color: c.textMuted),
                          ),
                        ),
                        const SizedBox(height: 18),
                        Text('What happened to this box? *', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: c.textSecondary)),
                        const SizedBox(height: 8),
                        Row(
                          children: [
                            _buildIncidentTypeChip('snatched', 'Snatched', c.danger, incidentType, (val) => setDialogState(() => incidentType = val)),
                            const SizedBox(width: 8),
                            _buildIncidentTypeChip('stolen', 'Stolen', c.warning, incidentType, (val) => setDialogState(() => incidentType = val)),
                            const SizedBox(width: 8),
                            _buildIncidentTypeChip('broken', 'Broken', c.warning, incidentType, (val) => setDialogState(() => incidentType = val)),
                          ],
                        ),
                        const SizedBox(height: 16),
                        // Date picker
                        Text('Incident Date *', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: c.textSecondary)),
                        const SizedBox(height: 6),
                        InkWell(
                          onTap: () async {
                            final picked = await showGmwfDatePicker(
                              context: ctx,
                              initialDate: incidentDate,
                              firstDate: DateTime(2020),
                              lastDate: DateTime.now(),
                            );
                            if (picked != null) {
                              setDialogState(() => incidentDate = picked);
                            }
                          },
                          borderRadius: BorderRadius.circular(10),
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                            decoration: BoxDecoration(
                              color: c.surfaceSunken,
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(color: c.border),
                            ),
                            child: Row(
                              children: [
                                Icon(Icons.calendar_today_rounded, size: 16, color: c.brand),
                                const SizedBox(width: 10),
                                Text(DateFormat('dd-MM-yyyy').format(incidentDate), style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: c.textPrimary)),
                                const Spacer(),
                                Icon(Icons.edit_rounded, size: 14, color: c.textMuted),
                              ],
                            ),
                          ),
                        ),
                        const SizedBox(height: 14),
                        _DialogField(label: 'Reported By (Collector / Staff)', controller: reporterCtrl, hint: 'Name of reporter', t: t),
                        const SizedBox(height: 14),
                        _DialogField(label: 'Police FIR / Complaint # (Optional)', controller: policeCtrl, hint: 'e.g. FIR-2026/89', t: t),
                        const SizedBox(height: 14),
                        _DialogField(label: 'Estimated Cash in Box Lost (PKR, Optional)', controller: lossCtrl, hint: '0', t: t, keyboardType: TextInputType.number),
                        const SizedBox(height: 14),
                        _DialogField(label: 'Incident Notes & Circumstances', controller: notesCtrl, hint: 'Describe what occurred...', t: t, maxLines: 2),
                        const SizedBox(height: 16),
                        // Immediate replacement option
                        Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: c.brand.withValues(alpha: 0.10),
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: c.brand.withValues(alpha: 0.35)),
                          ),
                          child: Row(
                            children: [
                              Checkbox(
                                value: immediatelyReplace,
                                onChanged: (val) => setDialogState(() => immediatelyReplace = val ?? true),
                              ),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text('Immediately assign a replacement box', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: c.textPrimary)),
                                    Text('Keep historical data and assign new box number for ${box.holderName}', style: TextStyle(fontSize: 11, color: c.textSecondary)),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 20),
                        _BoxDialogActions(
                          onCancel: () => Navigator.pop(ctx),
                          primaryLabel: 'Confirm Report',
                          danger: true,
                          onPrimary: () async {
                                  final lossAmt = double.tryParse(lossCtrl.text.trim().replaceAll(',', ''));
                                  final updatedBox = await DonationBoxStorage.reportIncident(
                                    boxId: box.id,
                                    incidentType: incidentType,
                                    incidentDate: DateFormat('yyyy-MM-dd').format(incidentDate),
                                    incidentReportedBy: reporterCtrl.text.trim(),
                                    incidentNotes: notesCtrl.text.trim(),
                                    policeReportNo: policeCtrl.text.trim(),
                                    estimatedCashLost: lossAmt,
                                  );

                                  if (ctx.mounted) Navigator.pop(ctx);
                                  _refresh();

                                  if (immediatelyReplace && mounted) {
                                    _showAssignReplacementBoxDialog(updatedBox);
                                  } else {
                                    if (mounted) {
                                      AppToast.showSnackBar(context, 
                                        SnackBar(
                                          content: Text('Incident logged for ${box.boxNumber}. Historical collections preserved.'),
                                          backgroundColor: context.comfort.warning,
                                        ),
                                      );
                                    }
                                  }
                                },
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }

  void _showAssignReplacementBoxDialog(DonationBox compromisedBox) {
    final boxNumCtrl = TextEditingController();
    final holderNameCtrl = TextEditingController(text: compromisedBox.holderName);
    final phoneCtrl = TextEditingController(text: compromisedBox.holderPhone);
    final addressCtrl = TextEditingController(text: compromisedBox.holderAddress);
    final areaCtrl = TextEditingController(text: compromisedBox.area);
    final notesCtrl = TextEditingController(text: 'Replacement for ${compromisedBox.boxNumber} (${compromisedBox.status.toUpperCase()})');

    showDialog(
      context: context,
      builder: (ctx) {
        final t = RoleThemeScope.dataOf(ctx);
        final c = ctx.comfort;
        return Dialog(
          insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 480),
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _BoxDialogHeader(
                      icon: Icons.sync_alt_rounded,
                      tone: c.brand,
                      title: 'Assign Replacement Box',
                      subtitle: 'Replaces ${compromisedBox.boxNumber} (${compromisedBox.status.toUpperCase()})',
                      trailing: IconButton(
                        onPressed: () => Navigator.pop(ctx),
                        icon: Icon(Icons.close_rounded, color: c.textMuted),
                      ),
                    ),
                    const SizedBox(height: 18),
                    _BoxDialogNotice(
                      tone: c.info,
                      icon: Icons.info_outline_rounded,
                      text: 'Historical collections for ${compromisedBox.boxNumber} will remain completely safe and linked in the audit ledger.',
                    ),
                    const SizedBox(height: 10),
                    _BoxDialogNotice(
                      tone: c.warning,
                      icon: Icons.edit_note_rounded,
                      text: 'Please manually enter the physical box number. Box numbers can never be reused.',
                    ),
                    const SizedBox(height: 14),
                    _DialogField(
                      label: 'New Unique Box Number * (Enter Manually)',
                      controller: boxNumCtrl,
                      hint: 'e.g. BOX-045',
                      autofocus: true,
                      t: t,
                    ),
                    const SizedBox(height: 12),
                    _DialogField(label: 'Holder Name *', controller: holderNameCtrl, hint: 'Name of person keeping box', t: t),
                    const SizedBox(height: 12),
                    _DialogField(label: 'Holder Phone', controller: phoneCtrl, hint: '03XX-XXXXXXX', t: t, keyboardType: TextInputType.phone),
                    const SizedBox(height: 12),
                    _DialogField(label: 'Area / Sector', controller: areaCtrl, hint: 'e.g. Market A', t: t),
                    const SizedBox(height: 12),
                    _DialogField(label: 'Full Address', controller: addressCtrl, hint: 'Shop / house address', t: t),
                    const SizedBox(height: 12),
                    _DialogField(label: 'Notes', controller: notesCtrl, hint: 'Optional remarks', t: t),
                    const SizedBox(height: 20),
                    _BoxDialogActions(
                      onCancel: () => Navigator.pop(ctx),
                      primaryLabel: 'Assign Box',
                      onPrimary: () async {
                              final newBoxNo = boxNumCtrl.text.trim().toUpperCase();
                              if (newBoxNo.isEmpty) {
                                AppToast.showSnackBar(ctx, 
                                  SnackBar(content: const Text('Please enter a new box number'), backgroundColor: context.comfort.danger),
                                );
                                return;
                              }
                              if (DonationBoxStorage.isBoxNumberTaken(newBoxNo)) {
                                AppToast.showSnackBar(ctx, 
                                  SnackBar(
                                    content: Text('Box number "$newBoxNo" has already been assigned in the past. An assigned box number can never be reused.'),
                                    backgroundColor: context.comfort.danger,
                                  ),
                                );
                                return;
                              }

                              final created = await DonationBoxStorage.assignReplacementBox(
                                compromisedBoxId: compromisedBox.id,
                                newBoxNumber: newBoxNo,
                                customHolderName: holderNameCtrl.text.trim(),
                                customPhone: phoneCtrl.text.trim(),
                                customAddress: addressCtrl.text.trim(),
                                customArea: areaCtrl.text.trim(),
                                notes: notesCtrl.text.trim(),
                              );

                              if (ctx.mounted) Navigator.pop(ctx);
                              _refresh();

                              if (mounted) {
                                AppToast.showSnackBar(context, 
                                  SnackBar(
                                    content: Text('Replacement Box ${created.boxNumber} successfully registered and linked!'),
                                    backgroundColor: context.comfort.success,
                                  ),
                                );
                              }
                            },
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  /// Box record in a dialog (from the Person Audit view), as before: each
  /// action closes the dialog first.
  void _showBoxDetail(DonationBox box) {
    showDialog(
      context: context,
      builder: (ctx) => Dialog(
        insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
        clipBehavior: Clip.antiAlias,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: 560, maxHeight: MediaQuery.of(ctx).size.height * 0.85),
          child: _BoxDetailPanel(
            box: box,
            branchId: widget.branchId,
            username: widget.username,
            onClose: () => Navigator.pop(ctx),
            onOpenBox: () {
              Navigator.pop(ctx);
              _showOpenBoxDialog(box);
            },
            onEditBox: () {
              Navigator.pop(ctx);
              _showEditBoxDialog(box);
            },
            onReportIncident: () {
              Navigator.pop(ctx);
              _showReportIncidentDialog(box);
            },
            onAssignReplacement: () {
              Navigator.pop(ctx);
              _showAssignReplacementBoxDialog(box);
            },
            onRefresh: _refresh,
          ),
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// BOX RECORD PANEL (right-hand panel, bottom sheet, or a dialog)
// ─────────────────────────────────────────────────────────────────────────────

/// The box record: incident / replacement notices, details, actions and the
/// opening history. Holds every action of the old box card menu and the old
/// detail dialog (Open Box, Report, Assign Replacement, Edit, yearly Report,
/// Copy Phone).
class _BoxDetailPanel extends StatefulWidget {
  final DonationBox box;
  final String branchId;
  final String username;
  final VoidCallback? onClose;
  final VoidCallback onOpenBox;
  final VoidCallback onEditBox;
  final VoidCallback onReportIncident;
  final VoidCallback onAssignReplacement;
  final VoidCallback onRefresh;

  const _BoxDetailPanel({
    super.key,
    required this.box,
    required this.branchId,
    required this.username,
    required this.onOpenBox,
    required this.onEditBox,
    required this.onReportIncident,
    required this.onAssignReplacement,
    required this.onRefresh,
    this.onClose,
  });

  @override
  State<_BoxDetailPanel> createState() => _BoxDetailPanelState();
}

class _BoxDetailPanelState extends State<_BoxDetailPanel> {
  late List<BoxOpening> _openings;
  int _reportYear = DateTime.now().year;

  @override
  void initState() {
    super.initState();
    _openings = DonationBoxStorage.getOpeningsForBox(widget.box.id);
  }

  @override
  void didUpdateWidget(covariant _BoxDetailPanel old) {
    super.didUpdateWidget(old);
    if (old.box.id != widget.box.id) {
      _openings = DonationBoxStorage.getOpeningsForBox(widget.box.id);
    }
  }

  void _copyPhone() {
    final box = widget.box;
    Clipboard.setData(ClipboardData(text: box.holderPhone));
    AppToast.showSnackBar(context,
      SnackBar(
        content: Text('Copied ${box.holderPhone} to clipboard'),
        duration: const Duration(seconds: 2),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final box = widget.box;
    final fmt = NumberFormat('#,##0');
    final totalCollected = _openings.fold<double>(0, (sum, o) => sum + o.amount);
    final c = context.comfort;
    final (_, statusTone, statusIcon) = _boxStatus(context, box);
    final canOpen = !box.isCompromised && !box.isReplaced;
    final canReplace = (box.isCompromised || box.isReplaced) && box.replacedByBoxId == null;

    return OfficeErpDetailPanel(
      title: box.boxNumber,
      subtitle: box.holderName,
      onClose: widget.onClose,
      leading: Container(
        width: 36,
        height: 36,
        alignment: Alignment.center,
        decoration: BoxDecoration(color: statusTone.withValues(alpha: 0.12), borderRadius: OfficeErp.radius),
        child: Icon(statusIcon, size: 18, color: statusTone),
      ),
      chips: [
        _boxStatusChip(context, box),
        if (box.isCompromised) OfficeErpChip(box.status.toUpperCase(), color: c.danger),
      ],
      actions: [
        if (canOpen)
          FilledButton.icon(
            onPressed: widget.onOpenBox,
            icon: const Icon(Icons.lock_open_rounded, size: 16),
            label: const Text('Open Box'),
          )
        else if (canReplace)
          FilledButton.icon(
            onPressed: widget.onAssignReplacement,
            icon: const Icon(Icons.sync_alt_rounded, size: 16),
            label: const Text('Assign Replacement Box'),
          ),
        if (!box.isCompromised)
          OutlinedButton.icon(
            onPressed: widget.onReportIncident,
            icon: Icon(Icons.report_problem_outlined, size: 16, color: c.danger),
            label: Text('Report', style: TextStyle(color: c.danger)),
          ),
        OutlinedButton.icon(
          onPressed: widget.onEditBox,
          icon: const Icon(Icons.edit_rounded, size: 16),
          label: const Text('Edit'),
        ),
        PopupMenuButton<String>(
          tooltip: 'Box Options',
          icon: Icon(Icons.more_vert_rounded, color: c.textSecondary),
          onSelected: (val) {
            if (val == 'open') widget.onOpenBox();
            if (val == 'yearly') _showYearlyReport();
            if (val == 'copy_phone' && box.holderPhone.isNotEmpty) _copyPhone();
          },
          itemBuilder: (ctx) {
            final c = ctx.comfort;
            Widget row(IconData icon, String label) => Row(children: [
                  Icon(icon, size: 16, color: c.textSecondary),
                  const SizedBox(width: Gsp.sp3),
                  Text(label, style: GText.body2(c.textPrimary)),
                ]);
            return [
              if (!canOpen) PopupMenuItem(value: 'open', height: 38, child: row(Icons.lock_open_rounded, 'Open Box & Collect')),
              PopupMenuItem(value: 'yearly', height: 38, child: row(Icons.download_rounded, 'Yearly Report')),
              if (box.holderPhone.isNotEmpty)
                PopupMenuItem(value: 'copy_phone', height: 38, child: row(Icons.copy_rounded, 'Copy Phone (${box.holderPhone})')),
            ];
          },
        ),
      ],
      children: [
        // Incident notice if the box is compromised
        if (box.isCompromised)
          Padding(
            padding: const EdgeInsets.only(top: Gsp.sp3),
            child: Container(
              padding: const EdgeInsets.all(Gsp.sp3),
              decoration: BoxDecoration(
                color: c.danger.withValues(alpha: 0.10),
                borderRadius: OfficeErp.radius,
                border: Border.all(color: c.danger.withValues(alpha: 0.35)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(Icons.report_problem_rounded, color: c.danger, size: 16),
                      const SizedBox(width: Gsp.sp2),
                      Expanded(
                        child: Text('INCIDENT REPORTED: ${box.status.toUpperCase()}', style: GText.label(c.danger)),
                      ),
                    ],
                  ),
                  const SizedBox(height: Gsp.sp2),
                  if (box.incidentDate != null && box.incidentDate!.isNotEmpty)
                    Text('Date: ${box.incidentDate} (Reported by: ${box.incidentReportedBy ?? "Staff"})', style: GText.caption(c.textSecondary)),
                  if (box.policeReportNo != null && box.policeReportNo!.isNotEmpty)
                    Text('FIR / Police Report #: ${box.policeReportNo}', style: GText.caption(c.textPrimary)),
                  if (box.estimatedCashLost != null && box.estimatedCashLost! > 0)
                    Text('Estimated Cash Lost: PKR ${fmt.format(box.estimatedCashLost)}', style: GText.label(c.danger)),
                  if (box.incidentNotes != null && box.incidentNotes!.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text('Notes: ${box.incidentNotes}', style: GText.caption(c.textSecondary).copyWith(fontStyle: FontStyle.italic)),
                    ),
                  if (box.replacedByBoxId != null)
                    Padding(
                      padding: const EdgeInsets.only(top: Gsp.sp2),
                      child: OfficeErpChip('Replaced by Box: ${box.replacedByBoxId}', color: c.info),
                    ),
                ],
              ),
            ),
          ),
        if (box.replacementForBoxId != null)
          Padding(
            padding: const EdgeInsets.only(top: Gsp.sp3),
            child: _BoxDialogNotice(
              tone: c.info,
              icon: Icons.sync_alt_rounded,
              text: 'This box is a replacement for compromised box ${box.replacementForBoxId}. Historical data has been transferred and preserved.',
            ),
          ),
        OfficeErpFacts(title: 'Box', facts: [
          ('Holder', box.holderName),
          if (box.holderPhone.isNotEmpty) ('Phone', box.holderPhone),
          if (box.area.isNotEmpty) ('Area / Zone', box.area),
          if (box.holderAddress.isNotEmpty) ('Address', box.holderAddress),
          ('Status', box.status.toUpperCase()),
          ('Registered', box.registeredDate),
          if (box.notes.isNotEmpty) ('Notes', box.notes),
        ]),
        OfficeErpFacts(title: 'Collections', facts: [
          ('Total Collected', 'PKR ${fmt.format(totalCollected)}'),
          ('Times Opened', '${_openings.length}'),
          if (box.lastOpenedDate != null) ('Last opened', box.lastOpenedDate!),
          if (box.lastOpenedAmount != null) ('Last amount', 'PKR ${fmt.format(box.lastOpenedAmount)}'),
        ]),
        Padding(
          padding: const EdgeInsets.only(top: Gsp.sp4, bottom: Gsp.sp2),
          child: Text('OPENING HISTORY', style: GText.overline(c.textMuted)),
        ),
        if (_openings.isEmpty)
          Container(
            padding: const EdgeInsets.all(Gsp.sp4),
            decoration: BoxDecoration(color: c.surfaceSunken, borderRadius: OfficeErp.radius),
            child: Center(child: Text('No openings recorded yet', style: GText.body2(c.textMuted))),
          )
        else
          Container(
            decoration: BoxDecoration(borderRadius: OfficeErp.radius, border: Border.all(color: c.border)),
            child: Column(children: [
              for (final (i, o) in _openings.take(20).indexed) _OpeningTimelineItem(opening: o, first: i == 0),
            ]),
          ),
      ],
    );
  }

  void _showYearlyReport() {
    showDialog(
      context: context,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setDialogState) {
            final c = ctx.comfort;
            final report = DonationBoxStorage.getYearlyReport(widget.box.id, _reportYear);
            final fmt = NumberFormat('#,##0');
            final totalAmount = report.fold<double>(0, (sum, r) => sum + r.amount);
            final openedCount = report.where((r) => r.wasOpened).length;
            final canNext = _reportYear < DateTime.now().year;

            return Dialog(
              insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
              clipBehavior: Clip.antiAlias,
              child: ConstrainedBox(
                constraints: BoxConstraints(maxWidth: 500, maxHeight: MediaQuery.of(ctx).size.height * 0.8),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    // Header
                    Container(
                      padding: const EdgeInsets.fromLTRB(20, 16, 12, 14),
                      decoration: BoxDecoration(border: Border(bottom: BorderSide(color: c.border))),
                      child: Row(
                        children: [
                          Container(
                            width: 32,
                            height: 32,
                            alignment: Alignment.center,
                            decoration: BoxDecoration(color: c.brandSoft, borderRadius: BorderRadius.circular(8)),
                            child: Icon(Icons.analytics_rounded, color: c.brand, size: 18),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Text('${widget.box.boxNumber} — $_reportYear Report', style: GText.h3(c.textPrimary)),
                          ),
                          // Year picker
                          IconButton(
                            tooltip: 'Previous year',
                            visualDensity: VisualDensity.compact,
                            onPressed: () => setDialogState(() => _reportYear--),
                            icon: const Icon(GIcons.back, size: 18),
                          ),
                          Text('$_reportYear', style: _tabular(GText.body2Bold(c.textPrimary))),
                          IconButton(
                            tooltip: 'Next year',
                            visualDensity: VisualDensity.compact,
                            onPressed: canNext ? () => setDialogState(() => _reportYear++) : null,
                            icon: const Icon(GIcons.forward, size: 18),
                          ),
                          IconButton(
                            tooltip: 'Close',
                            onPressed: () => Navigator.pop(ctx),
                            icon: Icon(Icons.close_rounded, color: c.textSecondary),
                          ),
                        ],
                      ),
                    ),
                    // Report grid
                    Flexible(
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.all(20),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            OfficeErpStatStrip([
                              OfficeErpStat(label: 'Opened', value: '$openedCount / 12', icon: Icons.lock_open_rounded),
                              OfficeErpStat(label: 'Total', value: 'PKR ${fmt.format(totalAmount)}', icon: Icons.payments_rounded, color: c.textSecondary),
                            ]),
                            const SizedBox(height: Gsp.sp3),
                            // Monthly rows
                            Container(
                              decoration: BoxDecoration(borderRadius: OfficeErp.radius, border: Border.all(color: c.border)),
                              child: Column(children: [
                                for (final (i, r) in report.indexed)
                                  Container(
                                    padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3, vertical: Gsp.sp2),
                                    decoration: BoxDecoration(border: i == 0 ? null : Border(top: BorderSide(color: c.border))),
                                    child: Row(
                                      children: [
                                        SizedBox(width: 90, child: Text(r.monthName, style: GText.body2Bold(c.textPrimary))),
                                        r.wasOpened
                                            ? OfficeErpChip('OPENED', color: c.success, icon: Icons.check_circle_rounded)
                                            : OfficeErpChip('NOT OPENED', color: c.danger, icon: Icons.cancel_rounded),
                                        const Spacer(),
                                        if (r.wasOpened) Text('PKR ${fmt.format(r.amount)}', style: _tabular(GText.body2Bold(c.textPrimary))),
                                      ],
                                    ),
                                  ),
                              ]),
                            ),
                          ],
                        ),
                      ),
                    ),
                    // Footer
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                      decoration: BoxDecoration(border: Border(top: BorderSide(color: c.border))),
                      child: Wrap(
                        alignment: WrapAlignment.end,
                        spacing: 12,
                        runSpacing: 8,
                        children: [
                          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Close')),
                          FilledButton.icon(
                            onPressed: () async {
                              await DonationBoxStorage.exportBoxYearlyReport(widget.box, _reportYear);
                              if (ctx.mounted) {
                                AppToast.showSnackBar(ctx,
                                  SnackBar(content: const Text('Report exported'), backgroundColor: ctx.comfort.success),
                                );
                              }
                            },
                            icon: const Icon(Icons.download_rounded, size: 18),
                            label: const Text('Download Excel'),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// HELPER WIDGETS
// ─────────────────────────────────────────────────────────────────────────────

/// Standard dialog title row: 32 px tinted icon square + title + subtitle.
class _BoxDialogHeader extends StatelessWidget {
  final IconData icon;
  final Color tone;
  final String title;
  final String? subtitle;
  final Widget? trailing;

  const _BoxDialogHeader({
    required this.icon,
    required this.tone,
    required this.title,
    this.subtitle,
    this.trailing,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    return Row(
      children: [
        Container(
          width: 32,
          height: 32,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: tone.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Icon(icon, size: 18, color: tone),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title,
                  style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700, color: c.textPrimary)),
              if (subtitle != null)
                Text(subtitle!, style: TextStyle(fontSize: 12, color: c.textSecondary)),
            ],
          ),
        ),
        if (trailing != null) trailing!,
      ],
    );
  }
}

/// Soft tinted status panel used inside dialogs.
class _BoxDialogNotice extends StatelessWidget {
  final Color tone;
  final IconData icon;
  final String text;

  const _BoxDialogNotice({required this.tone, required this.icon, required this.text});

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: tone.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: tone.withValues(alpha: 0.35)),
      ),
      child: Row(
        children: [
          Icon(icon, size: 16, color: tone),
          const SizedBox(width: 8),
          Expanded(
            child: Text(text, style: TextStyle(fontSize: 11.5, color: c.textSecondary)),
          ),
        ],
      ),
    );
  }
}

/// Standard dialog action row: TextButton (cancel) + FilledButton (main).
class _BoxDialogActions extends StatelessWidget {
  final VoidCallback onCancel;
  final String cancelLabel;
  final String primaryLabel;
  final VoidCallback? onPrimary;
  final bool danger;
  final bool busy;

  const _BoxDialogActions({
    required this.onCancel,
    required this.primaryLabel,
    required this.onPrimary,
    this.cancelLabel = 'Cancel',
    this.danger = false,
    this.busy = false,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    return Wrap(
      alignment: WrapAlignment.end,
      spacing: 8,
      runSpacing: 8,
      children: [
        TextButton(onPressed: onCancel, child: Text(cancelLabel)),
        FilledButton(
          onPressed: onPrimary,
          style: danger
              ? FilledButton.styleFrom(backgroundColor: c.danger, foregroundColor: c.onBrand)
              : null,
          child: busy
              ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
              : Text(primaryLabel),
        ),
      ],
    );
  }
}

class _DialogField extends StatelessWidget {
  final String label;
  final TextEditingController controller;
  final String hint;
  final RoleThemeData t;
  final TextInputType? keyboardType;
  final int maxLines;
  final List<TextInputFormatter>? inputFormatters;
  final FocusNode? focusNode;
  final TextInputAction? textInputAction;
  final ValueChanged<String>? onFieldSubmitted;
  final bool autofocus;

  const _DialogField({
    required this.label,
    required this.controller,
    required this.hint,
    required this.t,
    this.keyboardType,
    this.maxLines = 1,
    this.inputFormatters,
    this.focusNode,
    this.textInputAction,
    this.onFieldSubmitted,
    this.autofocus = false,
  });

  @override
  Widget build(BuildContext context) {
    // Theme (inputDecorationTheme) styles the field; `t` kept for callers.
    return TextField(
      controller: controller,
      focusNode: focusNode,
      autofocus: autofocus,
      textInputAction: textInputAction ?? (maxLines > 1 ? TextInputAction.newline : TextInputAction.next),
      onSubmitted: onFieldSubmitted,
      keyboardType: keyboardType,
      inputFormatters: inputFormatters ??
          (keyboardType == TextInputType.phone
              ? [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(11)]
              : (keyboardType == TextInputType.number
                  ? [FilteringTextInputFormatter.digitsOnly]
                  : null)),
      maxLines: maxLines,
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        floatingLabelBehavior: FloatingLabelBehavior.always,
      ),
    );
  }
}

/// One opening in the box history (a dense row: date, receipt #, collector,
/// notes, amount).
class _OpeningTimelineItem extends StatelessWidget {
  final BoxOpening opening;
  final bool first;

  const _OpeningTimelineItem({required this.opening, this.first = false});

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final fmt = NumberFormat('#,##0');
    final date = DateTime.tryParse(opening.openDate);
    final dateLabel = date != null ? DateFormat('dd-MM-yyyy').format(date) : opening.openDate;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3, vertical: Gsp.sp2),
      decoration: BoxDecoration(border: first ? null : Border(top: BorderSide(color: c.border))),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: Gsp.sp2,
                  runSpacing: 2,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(dateLabel, style: GText.body2Bold(c.textPrimary)),
                    if (opening.physicalReceiptNo != null && opening.physicalReceiptNo!.isNotEmpty)
                      OfficeErpChip('Receipt #: ${opening.physicalReceiptNo}'),
                  ],
                ),
                if (opening.collectedBy.isNotEmpty)
                  Text('by ${opening.collectedBy}', style: GText.caption(c.textMuted)),
                if (opening.notes.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(opening.notes, style: GText.caption(c.textMuted).copyWith(fontStyle: FontStyle.italic)),
                  ),
              ],
            ),
          ),
          Text('PKR ${fmt.format(opening.amount)}', style: _tabular(GText.body2Bold(c.textPrimary))),
        ],
      ),
    );
  }
}
