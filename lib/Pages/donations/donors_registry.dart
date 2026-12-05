// lib/pages/donations/donors_registry.dart
//
// Donor Registry — searchable donor list with contribution summary and
// household actions.
// Rebuilt 2026-12-02 on the Office ERP kit (lib/widgets/erp/office_erp.dart):
// slim stat strip · toolbar (search, Type / Branch show-hide filters, Add) ·
// dense sortable table of households · record panel on the right (bottom
// sheet on narrow screens). The widget is hosted inside other pages (Donations
// tab, office boy, registry dialog), so it draws no page title of its own.
// Data, saving, totals and reports are unchanged. Colours come from
// context.comfort only.

import 'package:flutter/material.dart';
import 'package:gmwf/widgets/gmwf_pickers.dart';
import 'package:gmwf_ui/gmwf_ui.dart' hide AppToast;
import 'package:gmwf/design/components/app_toast.dart';
import 'package:gmwf/widgets/erp/office_erp.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import 'package:gmwf/pages/donations/donations_shared.dart';
import 'package:gmwf/services/donations_local_storage.dart';
import 'package:gmwf/services/local_storage_service.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gmwf/providers/donors_provider.dart';

// ─────────────────────────────────────────────────────────────────────────────
// DIALOG SHELL (office/offboard_dialog.dart: header · scrolling body · footer)
// ─────────────────────────────────────────────────────────────────────────────

Widget _registryDialog(
  BuildContext ctx, {
  required IconData icon,
  required String title,
  String? subtitle,
  Color? tone,
  required Widget body,
  required List<Widget> actions,
  double maxWidth = 520,
}) {
  final c = ctx.comfort;
  final t = tone ?? c.brand;
  return Dialog(
    insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
    clipBehavior: Clip.antiAlias,
    child: ConstrainedBox(
      constraints: BoxConstraints(maxWidth: maxWidth, maxHeight: 760),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            padding: const EdgeInsetsDirectional.fromSTEB(20, 16, 12, 14),
            decoration: BoxDecoration(border: Border(bottom: BorderSide(color: c.border))),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 32,
                  height: 32,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(color: t.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(8)),
                  child: Icon(icon, color: t, size: 18),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(title,
                          style: Theme.of(ctx).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700, color: c.textPrimary)),
                      if (subtitle != null) ...[
                        const SizedBox(height: 2),
                        Text(subtitle, style: GText.caption(c.textSecondary)),
                      ],
                    ],
                  ),
                ),
                IconButton(
                  tooltip: 'Close',
                  onPressed: () => Navigator.pop(ctx),
                  icon: Icon(GIcons.close, color: c.textSecondary),
                ),
              ],
            ),
          ),
          Flexible(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(20),
              child: body,
            ),
          ),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
            decoration: BoxDecoration(border: Border(top: BorderSide(color: c.border))),
            child: Wrap(
              alignment: WrapAlignment.end,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 12,
              runSpacing: 8,
              children: actions,
            ),
          ),
        ],
      ),
    ),
  );
}

// ─────────────────────────────────────────────────────────────────────────────
// ENTRY POINT
// ─────────────────────────────────────────────────────────────────────────────

class DonorRegistryDialog extends StatelessWidget {
  final String branchId;
  final String branchName;
  const DonorRegistryDialog({
    super.key,
    required this.branchId,
    required this.branchName,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          // Wide enough for the table plus the record panel on desktop.
          maxWidth: 1180,
          maxHeight: MediaQuery.of(context).size.height * 0.85,
        ),
        child: Column(
          children: [
            // ── Header ──────────────────────────────────────────────────────
            Container(
              padding: const EdgeInsetsDirectional.fromSTEB(20, 16, 12, 14),
              decoration: BoxDecoration(
                border: Border(bottom: BorderSide(color: c.border)),
              ),
              child: Row(
                children: [
                  Container(
                    width: 32,
                    height: 32,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: c.brand.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Icon(Icons.group_rounded, color: c.brand, size: 18),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('Donor Registry',
                            style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700, color: c.textPrimary)),
                        Text('All registered donors & their contribution history', style: GText.caption(c.textSecondary)),
                      ],
                    ),
                  ),
                  IconButton(
                    onPressed: () => Navigator.pop(context),
                    tooltip: 'Close',
                    icon: Icon(GIcons.close, color: c.textSecondary),
                  ),
                ],
              ),
            ),
            Expanded(
              child: ColoredBox(
                color: c.background,
                child: DonorRegistryWidget(branchId: branchId, branchName: branchName),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class DonorRegistryWidget extends ConsumerStatefulWidget {
  final String branchId;
  final String branchName;
  const DonorRegistryWidget({
    super.key,
    required this.branchId,
    required this.branchName,
  });

  @override
  ConsumerState<DonorRegistryWidget> createState() => _DonorRegistryWidgetState();
}

class _DonorRegistryWidgetState extends ConsumerState<DonorRegistryWidget> {
  static const _typeKey = 'donor_registry_type';
  static const _branchKey = 'donor_registry_branch';

  final _search = TextEditingController();
  String _query = '';
  String? _selectedId;
  Set<String> _hiddenTypes = {};
  Set<String> _hiddenBranches = {};

  @override
  void initState() {
    super.initState();
    DonationsLocalStorage.init();
    _hiddenTypes = OfficeErpPickFilter.loadHidden(_typeKey);
    _hiddenBranches = OfficeErpPickFilter.loadHidden(_branchKey);
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  static String _typeOf(List<DonorRecord> g) => g.length > 1 ? 'household' : 'single';
  static String _branchOf(List<DonorRecord> g) => g.first.branchId.toUpperCase();

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    return ref.watch(donorGroupsProvider(widget.branchId)).when(
          data: (households) => _content(context, households),
          loading: () => Center(child: CircularProgressIndicator(color: c.brand)),
          error: (e, _) => Center(child: Text('Error: $e', style: GText.body2(c.danger))),
        );
  }

  Widget _content(BuildContext context, List<List<DonorRecord>> households) {
    final c = context.comfort;
    final narrow = MediaQuery.sizeOf(context).width < 700;
    final pad = narrow ? Gsp.sp4 : OfficeErp.pagePad;

    // Same search as before: any member's name, phone, CNIC, place or branch code.
    final searched = _query.isEmpty
        ? households
        : households
            .where((group) => group.any((d) =>
                d.name.toLowerCase().contains(_query) ||
                d.phones.any((p) => p.toLowerCase().contains(_query)) ||
                (d.cnic?.toLowerCase().contains(_query) ?? false) ||
                (d.place?.toLowerCase().contains(_query) ?? false) ||
                LocalStorageService.getBranchCode(d.branchId).contains(_query)))
            .toList();

    final typeCounts = <String, int>{};
    final branchCounts = <String, int>{};
    for (final g in households) {
      typeCounts.update(_typeOf(g), (v) => v + 1, ifAbsent: () => 1);
      branchCounts.update(_branchOf(g), (v) => v + 1, ifAbsent: () => 1);
    }
    final branchOptions = {for (final b in (branchCounts.keys.toList()..sort())) b: b.isEmpty ? '—' : b};

    final filtered = (_hiddenTypes.isEmpty && _hiddenBranches.isEmpty)
        ? searched
        : [
            for (final g in searched)
              if (!_hiddenTypes.contains(_typeOf(g)) && !_hiddenBranches.contains(_branchOf(g))) g,
          ];

    final totalDonors = households.fold<int>(0, (s, g) => s + g.length);
    final householdCount = typeCounts['household'] ?? 0;

    return LayoutBuilder(builder: (context, box) {
      final wide = box.maxWidth >= 1000;
      List<DonorRecord>? selected;
      if (_selectedId != null) {
        for (final g in filtered) {
          if (g.any((m) => m.id == _selectedId)) {
            selected = g;
            break;
          }
        }
      }

      final table = OfficeErpTable<List<DonorRecord>>(
        rows: filtered,
        rowKey: (g) => g.first.id,
        selectedKey: selected?.first.id,
        minWidth: 640,
        pageSizes: const [50, 100, 200],
        empty: _EmptyState(query: _query),
        onRowTap: (g) {
          if (wide) {
            setState(() => _selectedId = g.first.id == selected?.first.id ? null : g.first.id);
          } else {
            OfficeErp.showDetail(
              context,
              (sheetCtx) => _HouseholdPanel(
                memberIds: g.map((m) => m.id).toSet(),
                branchId: widget.branchId,
                branchName: widget.branchName,
                onClose: () => Navigator.pop(sheetCtx),
              ),
            );
          }
        },
        columns: [
          OfficeErpColumn(
            label: 'Donor',
            flex: 4,
            sortValue: (g) => g.first.name.toLowerCase(),
            cell: (g) => OfficeErpCell.primary(
              context,
              g.length > 1 ? '${g.first.name} Household' : g.first.name,
              sub: g.first.phones.isNotEmpty ? g.first.phones.first : 'No Phone',
              leading: Icon(g.length > 1 ? Icons.house_rounded : GIcons.donor, size: 18, color: c.textMuted),
            ),
          ),
          OfficeErpColumn(
            label: 'Members',
            width: 90,
            numeric: true,
            sortValue: (g) => g.length,
            cell: (g) => OfficeErpCell.mono(context, '${g.length}'),
          ),
          OfficeErpColumn(
            label: 'Place',
            flex: 2,
            hideBelow: 760,
            sortValue: (g) => (g.first.place ?? '').toLowerCase(),
            cell: (g) => OfficeErpCell.text(context, g.first.place ?? ''),
          ),
          OfficeErpColumn(
            label: 'Since',
            flex: 2,
            sortValue: (g) => g.first.joinedSince ?? '',
            cell: (g) => OfficeErpCell.text(context, g.first.joinedSince ?? '', muted: g.first.joinedSince == null),
          ),
          OfficeErpColumn(
            label: 'Home branch',
            flex: 2,
            sortValue: _branchOf,
            cell: (g) => OfficeErpCell.text(context, _branchOf(g)),
          ),
          OfficeErpColumn(
            label: 'CNIC',
            flex: 2,
            hideBelow: 900,
            cell: (g) => OfficeErpCell.mono(context, g.first.cnic ?? ''),
          ),
        ],
      );

      final card = OfficeErpCard(
        toolbar: OfficeErpToolbar(
          search: _search,
          searchHint: 'Search by name or phone…',
          onSearch: (v) => setState(() => _query = v.trim().toLowerCase()),
          filters: [
            OfficeErpPickFilter(
              label: 'Type',
              width: 170,
              storageKey: _typeKey,
              options: const {'household': 'Households', 'single': 'Single donors'},
              counts: typeCounts,
              hidden: _hiddenTypes,
              onChanged: (v) => setState(() => _hiddenTypes = v),
            ),
            if (branchOptions.length > 1)
              OfficeErpPickFilter(
                label: 'Home branch',
                width: 180,
                storageKey: _branchKey,
                options: branchOptions,
                counts: branchCounts,
                hidden: _hiddenBranches,
                onChanged: (v) => setState(() => _hiddenBranches = v),
              ),
          ],
          trailing: [
            FilledButton.icon(
              onPressed: () => _showAddNewDonorDialog(context),
              icon: const Icon(Icons.person_add_rounded, size: 16),
              label: const Text('Add'),
            ),
          ],
        ),
        child: table,
      );

      return Padding(
        padding: EdgeInsetsDirectional.fromSTEB(pad, pad, pad, Gsp.sp3),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            OfficeErpStatStrip([
              OfficeErpStat(label: 'Donors', value: '$totalDonors', icon: GIcons.donor),
              OfficeErpStat(label: 'Households', value: '$householdCount', icon: Icons.house_rounded, color: c.info),
              OfficeErpStat(label: 'Single donors', value: '${typeCounts['single'] ?? 0}', icon: GIcons.profile, color: c.textSecondary),
              OfficeErpStat(label: 'Shown', value: '${filtered.length}', caption: 'of ${households.length}', icon: GIcons.filter, color: c.textSecondary),
            ]),
            const SizedBox(height: Gsp.sp3),
            Expanded(
              child: (wide && selected != null)
                  ? Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                      Expanded(child: card),
                      const SizedBox(width: Gsp.sp4),
                      SizedBox(
                        width: OfficeErp.panelWidth,
                        child: _HouseholdPanel(
                          key: ValueKey(selected.first.id),
                          memberIds: selected.map((m) => m.id).toSet(),
                          branchId: widget.branchId,
                          branchName: widget.branchName,
                          onClose: () => setState(() => _selectedId = null),
                        ),
                      ),
                    ])
                  : card,
            ),
          ],
        ),
      );
    });
  }

  void _showAddNewDonorDialog(BuildContext context) {
    final nameCtrl = TextEditingController();
    final phoneCtrl = TextEditingController();
    final bankNameCtrl = TextEditingController();
    final bankCtrl = TextEditingController();
    final placeCtrl = TextEditingController();
    final joinedSinceCtrl = TextEditingController();
    final balanceCtrl = TextEditingController();

    showDialog(
      context: context,
      builder: (ctx) => _registryDialog(
        ctx,
        icon: Icons.person_add_rounded,
        title: 'Add New Donor',
        body: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(controller: nameCtrl, decoration: const InputDecoration(labelText: 'Full Name')),
            const SizedBox(height: 12),
            TextField(
              controller: phoneCtrl,
              keyboardType: TextInputType.phone,
              inputFormatters: [
                FilteringTextInputFormatter.digitsOnly,
                LengthLimitingTextInputFormatter(11),
              ],
              decoration: const InputDecoration(labelText: 'Phone Number (11 digits)'),
            ),
            const SizedBox(height: 12),
            TextField(controller: placeCtrl, decoration: const InputDecoration(labelText: 'Place / City (Optional)')),
            const SizedBox(height: 12),
            TextField(controller: bankNameCtrl, decoration: const InputDecoration(labelText: 'Account Name (Optional)')),
            const SizedBox(height: 12),
            TextField(controller: bankCtrl, decoration: const InputDecoration(labelText: 'Bank Account / IBAN (Optional)')),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: joinedSinceCtrl,
                    readOnly: true,
                    onTap: () async {
                      final d = await showGmwfDatePicker(
                        context: context,
                        initialDate: DateTime.now(),
                        firstDate: DateTime(1980),
                        lastDate: DateTime.now(),
                      );
                      if (d != null) joinedSinceCtrl.text = DateFormat('yyyy-MM-dd').format(d);
                    },
                    decoration: const InputDecoration(labelText: 'Joined Since (Optional)', suffixIcon: Icon(GIcons.calendar, size: 16)),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: TextField(
                    controller: balanceCtrl,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(labelText: 'Historical Total (Optional)', prefixText: 'PKR '),
                  ),
                ),
              ],
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(
            onPressed: () {
              final name = nameCtrl.text.trim();
              final phone = phoneCtrl.text.trim();
              if (name.isEmpty) return;

              if (phone.isEmpty) {
                AppToast.showSnackBar(context,
                    const SnackBar(content: Text('Phone number is required to register a donor in the registry.')));
                return;
              }

              // Duplicate check: Same Name + Same Phone globally
              final existingList = DonationsLocalStorage.getAllDonors('all')
                  .where((d) => d.name.toLowerCase() == name.toLowerCase() && d.phones.contains(phone))
                  .toList();

              if (existingList.isNotEmpty) {
                final d = existingList.first;
                AppToast.showSnackBar(context,
                    SnackBar(content: Text('A donor with this name and phone already exists in ${d.branchId.toUpperCase()}.')));
                return;
              }

              final accounts = <String>[];
              if (bankCtrl.text.isNotEmpty) {
                accounts.add('${bankNameCtrl.text.isNotEmpty ? '${bankNameCtrl.text} - ' : ''}${bankCtrl.text}');
              }

              final newDonor = DonorRecord(
                id: DateTime.now().millisecondsSinceEpoch.toString(),
                name: name,
                phones: [phone],
                accountNumbers: accounts,
                address: '',
                branchId: widget.branchId,
                createdAt: DateTime.now().toIso8601String(),
                place: placeCtrl.text.trim().isNotEmpty ? placeCtrl.text.trim() : null,
                joinedSince: joinedSinceCtrl.text.trim().isNotEmpty ? joinedSinceCtrl.text.trim() : null,
                openingBalance: double.tryParse(balanceCtrl.text.trim()) ?? 0.0,
              );

              DonationsLocalStorage.saveDonor(newDonor);
              Navigator.pop(ctx);
              AppToast.showSnackBar(context, const SnackBar(content: Text('New donor registered successfully')));
            },
            child: const Text('Register Donor'),
          ),
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// HOUSEHOLD PANEL (was the expanded donor card)
// ─────────────────────────────────────────────────────────────────────────────

/// Record panel for one household / donor. It looks its members up in the
/// donor provider by id, so it stays current after an edit, also when shown
/// in the bottom sheet on narrow screens.
class _HouseholdPanel extends ConsumerStatefulWidget {
  final Set<String> memberIds;
  final String branchId;
  final String branchName;
  final VoidCallback? onClose;
  const _HouseholdPanel({
    super.key,
    required this.memberIds,
    required this.branchId,
    required this.branchName,
    this.onClose,
  });

  @override
  ConsumerState<_HouseholdPanel> createState() => _HouseholdPanelState();
}

class _HouseholdPanelState extends ConsumerState<_HouseholdPanel> {
  late Set<String> _ids = {...widget.memberIds};
  List<DonorRecord> _members = const [];
  String _loadedFor = '';

  double _totalAmount = 0;
  double _cashAmount = 0;
  double _goodsAmount = 0;
  double _historicalTotal = 0;
  List<Map<String, dynamic>>? _allDonations;
  Map<String, ({double cash, double goods, double total})> _memberTotals = {};

  String get _signature => (_members.map((m) => '${m.id}:${m.openingBalance}').toList()..sort()).join('|');

  Future<void> _loadDonations() async {
    if (_allDonations != null) return;

    final memberIds = _members.map((m) => m.id).toSet();
    final memberPhones = _members
        .expand((m) => m.phones)
        .map((p) => p.replaceAll(RegExp(r'\D'), ''))
        .where((p) => p.isNotEmpty)
        .toSet();

    final all = DonationsLocalStorage.getAllDonations('all');
    final collectedDocs = <Map<String, dynamic>>[];
    final totals = <String, ({double cash, double goods, double total})>{};
    for (var m in _members) {
      totals[m.id] = (cash: m.openingBalance, goods: 0.0, total: m.openingBalance);
    }

    final historical = _members.fold(0.0, (sum, m) => sum + m.openingBalance);
    double collectiveCash = historical;
    double collectiveGoods = 0.0;

    for (var r in all) {
      final d = r.toMap();
      final dId = d['donorId']?.toString() ?? '';
      final p = (d['phone'] as String? ?? '').replaceAll(RegExp(r'\D'), '');

      bool matchesId = memberIds.contains(dId);
      bool matchesPhone = p.isNotEmpty && memberPhones.contains(p);

      if (matchesId || matchesPhone) {
        collectedDocs.add(d);
        final amt = (d['amount'] as num?)?.toDouble() ?? 0.0;
        final prob = (d['probableAmount'] as num?)?.toDouble() ?? 0.0;
        final isGoods = (d['entryType'] as String? ?? 'cash') == 'goods';

        if (isGoods) {
          collectiveGoods += prob;
        } else {
          collectiveCash += amt;
        }

        if (matchesId) {
          final existing = totals[dId] ?? (cash: 0.0, goods: 0.0, total: 0.0);
          if (isGoods) {
            totals[dId] = (
              cash: existing.cash,
              goods: existing.goods + prob,
              total: existing.total + prob,
            );
          } else {
            totals[dId] = (
              cash: existing.cash + amt,
              goods: existing.goods,
              total: existing.total + amt,
            );
          }
        }
      }
    }

    collectedDocs.sort((a, b) => (b['date'] as String? ?? '').compareTo(a['date'] as String? ?? ''));

    if (mounted) {
      setState(() {
        _allDonations = collectedDocs;
        _totalAmount = collectiveCash + collectiveGoods;
        _cashAmount = collectiveCash;
        _goodsAmount = collectiveGoods;
        _historicalTotal = historical;
        _memberTotals = totals;
      });
    }
  }

  Future<void> _downloadHouseholdReport() async {
    if (_allDonations == null) await _loadDonations();
    if (!mounted) return;
    if (_allDonations!.isEmpty) {
      _snack('No donations found for this household.', context);
      return;
    }

    // We use the first member as the primary representative for the report metadata
    await downloadDonorWeeklyReport(
      _members.first,
      _allDonations!,
      context,
      title: 'Household Collective Report',
    );
  }

  Future<void> _downloadWeeklyReport(DonorRecord donor) async {
    if (_allDonations == null) await _loadDonations();
    if (!mounted) return;
    if (_allDonations == null || _allDonations!.isEmpty) {
      _snack('No donations found for this donor.', context);
      return;
    }

    final donorDonations = _allDonations!.where((d) => d['donorId'] == donor.id).toList();
    if (donorDonations.isEmpty) {
      _snack('No individual donations found for ${donor.name}.', context);
      return;
    }

    final now = DateTime.now();
    final thirtyDaysAgo = now.subtract(const Duration(days: 30));

    final filtered = donorDonations.where((d) {
      final date = DateTime.tryParse(d['date'] as String? ?? '') ?? DateTime.now();
      return date.isAfter(thirtyDaysAgo);
    }).toList();

    if (filtered.isEmpty) {
      _snack('No donations found in the last 30 days for ${donor.name}.', context);
      return;
    }

    await downloadDonorWeeklyReport(donor, filtered, context, title: 'Contribution Report');
  }

  /// The provider group that holds the most of the ids we know.
  List<DonorRecord>? _findGroup(List<List<DonorRecord>> groups) {
    List<DonorRecord>? best;
    var bestHits = 0;
    for (final g in groups) {
      final hits = g.where((m) => _ids.contains(m.id)).length;
      if (hits > bestHits) {
        best = g;
        bestHits = hits;
      }
    }
    return best;
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final groups = ref.watch(donorGroupsProvider(widget.branchId)).valueOrNull;
    final group = groups == null ? null : _findGroup(groups);
    if (group != null) {
      _members = group;
      _ids = group.map((m) => m.id).toSet();
    }
    if (_members.isEmpty) {
      return OfficeErpDetailPanel(
        title: 'Donor',
        onClose: widget.onClose,
        children: [
          Padding(
            padding: const EdgeInsets.all(Gsp.sp5),
            child: Center(child: CircularProgressIndicator(strokeWidth: 2, color: c.brand)),
          ),
        ],
      );
    }

    // (Re)load the totals once per member set.
    final sig = _signature;
    if (sig != _loadedFor) {
      _loadedFor = sig;
      _allDonations = null;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _loadDonations();
      });
    }

    final isHousehold = _members.length > 1;
    final head = _members.first; // Earliest created
    final fmt = NumberFormat('#,###');

    return OfficeErpDetailPanel(
      title: isHousehold ? '${head.name} Household' : head.name,
      subtitle: head.phones.isNotEmpty ? head.phones.first : 'No Phone',
      onClose: widget.onClose,
      leading: Container(
        width: 40,
        height: 40,
        alignment: Alignment.center,
        decoration: BoxDecoration(color: c.brandSoft, shape: BoxShape.circle),
        child: Icon(isHousehold ? Icons.house_rounded : Icons.person_rounded, color: c.brand, size: 20),
      ),
      chips: [
        if (isHousehold) OfficeErpChip('${_members.length} MEMBERS', color: c.info),
        if (head.joinedSince != null) OfficeErpChip('Since ${head.joinedSince}', color: c.brand),
      ],
      actions: [
        OutlinedButton.icon(
          onPressed: () => showEditDonorDialog(context, head),
          icon: const Icon(GIcons.edit, size: 16),
          label: const Text('Edit Household'),
        ),
        OutlinedButton.icon(
          onPressed: _downloadHouseholdReport,
          icon: const Icon(Icons.picture_as_pdf_rounded, size: 16),
          label: const Text('Download Report'),
        ),
      ],
      children: [
        if (_allDonations == null)
          Padding(
            padding: const EdgeInsets.all(Gsp.sp5),
            child: Center(child: CircularProgressIndicator(strokeWidth: 2, color: c.brand)),
          )
        else ...[
          OfficeErpFacts(title: 'Contribution', facts: [
            ('Cash Contrib.', 'PKR ${fmt.format(_cashAmount)}'),
            ('Goods Contrib.', 'PKR ${fmt.format(_goodsAmount)}'),
            ('Total Household', 'PKR ${fmt.format(_totalAmount)}'),
            if (_historicalTotal > 0) ('Opening Bal', 'PKR ${fmt.format(_historicalTotal)}'),
            ('Records', '${_allDonations!.length}'),
            ('Home Branch', head.branchId.toUpperCase()),
          ]),
          Padding(
            padding: const EdgeInsetsDirectional.only(top: Gsp.sp4, bottom: Gsp.sp2),
            child: Row(children: [
              Expanded(child: Text('HOUSEHOLD MEMBERS', style: GText.overline(c.textMuted))),
              TextButton.icon(
                onPressed: () => _showAddMemberDialog(context, head),
                icon: const Icon(Icons.person_add_alt_1_rounded, size: 14),
                label: const Text('Add Member'),
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  minimumSize: const Size(0, 28),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
              ),
            ]),
          ),
          Container(
            decoration: BoxDecoration(borderRadius: OfficeErp.radius, border: Border.all(color: c.border)),
            child: Column(children: [
              for (final (i, m) in _members.indexed)
                Container(
                  decoration: BoxDecoration(border: i == 0 ? null : Border(top: BorderSide(color: c.border))),
                  padding: const EdgeInsetsDirectional.fromSTEB(Gsp.sp3, Gsp.sp2, Gsp.sp1, Gsp.sp2),
                  child: Row(children: [
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text(m.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.body2Bold(c.textPrimary)),
                        if (m.joinedSince != null) Text('Joined ${m.joinedSince}', style: GText.caption(c.textMuted)),
                        Text(
                          'Cash: ${fmt.format(_memberTotals[m.id]?.cash ?? 0)} · Goods: ${fmt.format(_memberTotals[m.id]?.goods ?? 0)}',
                          style: GText.caption(c.textMuted),
                        ),
                      ]),
                    ),
                    Text('PKR ${fmt.format(_memberTotals[m.id]?.total ?? 0)}',
                        style: GText.label(c.textPrimary).copyWith(fontFeatures: const [FontFeature.tabularFigures()])),
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      icon: Icon(GIcons.edit, size: 16, color: c.textSecondary),
                      onPressed: () => showEditDonorDialog(context, m),
                      tooltip: 'Edit',
                    ),
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      icon: Icon(GIcons.download, size: 16, color: c.textSecondary),
                      onPressed: () => _downloadWeeklyReport(m),
                      tooltip: 'Report',
                    ),
                    // Only show Remove if this is not the sole member
                    if (_members.length > 1)
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        icon: Icon(Icons.person_remove_alt_1_rounded, size: 16, color: c.danger),
                        onPressed: () => _removeMemberFromHousehold(context, m),
                        tooltip: 'Remove from household',
                      ),
                  ]),
                ),
            ]),
          ),
        ],
      ],
    );
  }

  // ── Add a new person to this household ──────────────────────────────────────
  void _showAddMemberDialog(BuildContext context, DonorRecord head) {
    // The household key is the head's id. All members share this householdId.
    final householdId = head.householdId ?? head.id;
    final members = List<DonorRecord>.from(_members);
    final allDonors = DonationsLocalStorage.getAllDonors(widget.branchId);
    // Donors not yet in this household
    final unlinked = allDonors
        .where((d) =>
            d.id != head.id && (d.householdId == null || d.householdId!.isEmpty) && !members.any((m) => m.id == d.id))
        .toList();

    final nameCtrl = TextEditingController();
    final phoneCtrl = TextEditingController();
    final placeCtrl = TextEditingController();
    bool createNew = true;
    DonorRecord? selectedExisting;

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => _registryDialog(
          ctx,
          icon: Icons.person_add_alt_1_rounded,
          title: 'Add Household Member',
          subtitle: 'Adding to ${head.name}\'s household',
          maxWidth: 460,
          body: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Toggle: Create new vs link existing
              Row(
                children: [
                  Expanded(
                    child: _ToggleChip(
                      label: 'New Person',
                      icon: Icons.person_add_rounded,
                      selected: createNew,
                      onTap: () => setLocal(() => createNew = true),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: _ToggleChip(
                      label: 'Link Existing',
                      icon: Icons.link_rounded,
                      selected: !createNew,
                      onTap: unlinked.isEmpty ? null : () => setLocal(() => createNew = false),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              if (createNew) ...[
                TextField(
                  controller: nameCtrl,
                  decoration: const InputDecoration(labelText: 'Full Name'),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: phoneCtrl,
                  keyboardType: TextInputType.phone,
                  inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(11)],
                  decoration: const InputDecoration(labelText: 'Phone (optional)'),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: placeCtrl,
                  decoration: const InputDecoration(labelText: 'Place / City (optional)'),
                ),
              ] else ...[
                if (unlinked.isEmpty)
                  Text('No unlinked donors available in this branch.', style: GText.body2(ctx.comfort.textSecondary))
                else
                  DropdownButtonFormField<DonorRecord>(
                    initialValue: selectedExisting,
                    isExpanded: true,
                    decoration: const InputDecoration(labelText: 'Select donor to link'),
                    items: unlinked
                        .map((d) => DropdownMenuItem(
                              value: d,
                              child: Text('${d.name}  ${d.phone.isNotEmpty ? "(${d.phone})" : ""}',
                                  style: GText.body2(ctx.comfort.textPrimary)),
                            ))
                        .toList(),
                    onChanged: (v) => setLocal(() => selectedExisting = v),
                  ),
              ],
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
            FilledButton(
              onPressed: () {
                if (createNew) {
                  final name = nameCtrl.text.trim();
                  if (name.isEmpty) return;
                  final newMember = DonorRecord(
                    id: DateTime.now().millisecondsSinceEpoch.toString(),
                    name: name,
                    phones: phoneCtrl.text.trim().isNotEmpty ? [phoneCtrl.text.trim()] : [],
                    branchId: widget.branchId,
                    createdAt: DateTime.now().toIso8601String(),
                    householdId: householdId,
                    place: placeCtrl.text.trim().isNotEmpty ? placeCtrl.text.trim() : null,
                  );
                  // Also tag the head with householdId if not already set
                  if (head.householdId == null || head.householdId!.isEmpty) {
                    DonationsLocalStorage.saveDonor(head.copyWith(householdId: householdId));
                  }
                  DonationsLocalStorage.saveDonor(newMember);
                  _ids.add(newMember.id);
                  Navigator.pop(ctx);
                  _snack('$name added to ${head.name}\'s household', context);
                } else {
                  if (selectedExisting == null) return;
                  // Tag the head if not yet in a household
                  if (head.householdId == null || head.householdId!.isEmpty) {
                    DonationsLocalStorage.saveDonor(head.copyWith(householdId: householdId));
                  }
                  // Tag all existing members
                  for (final m in members) {
                    if (m.householdId == null || m.householdId!.isEmpty) {
                      DonationsLocalStorage.saveDonor(m.copyWith(householdId: householdId));
                    }
                  }
                  DonationsLocalStorage.saveDonor(selectedExisting!.copyWith(householdId: householdId));
                  _ids.add(selectedExisting!.id);
                  Navigator.pop(ctx);
                  _snack('${selectedExisting!.name} linked to ${head.name}\'s household', context);
                }
              },
              child: const Text('Add to Household'),
            ),
          ],
        ),
      ),
    );
  }

  // ── Remove a member from this household (detaches, doesn't delete) ───────────
  void _removeMemberFromHousehold(BuildContext context, DonorRecord member) {
    showDialog(
      context: context,
      builder: (ctx) => _registryDialog(
        ctx,
        icon: Icons.person_remove_alt_1_rounded,
        tone: ctx.comfort.danger,
        title: 'Remove from Household?',
        maxWidth: 440,
        body: Text(
          '"${member.name}" will be removed from this household and become an independent donor. Their donation records will not be affected.',
          style: GText.body2(ctx.comfort.textSecondary),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: ctx.comfort.danger, foregroundColor: ctx.comfort.onBrand),
            onPressed: () {
              // Clear householdId to detach
              final detached = DonorRecord(
                id: member.id,
                name: member.name,
                phones: member.phones,
                accountNumbers: member.accountNumbers,
                address: member.address,
                branchId: member.branchId,
                createdAt: member.createdAt,
                cnic: member.cnic,
                householdId: null, // detached
                notes: member.notes,
                place: member.place,
                joinedSince: member.joinedSince,
                openingBalance: member.openingBalance,
              );
              DonationsLocalStorage.saveDonor(detached);
              _ids.remove(member.id);
              Navigator.pop(ctx);
              _snack('${member.name} removed from household', context);
            },
            child: const Text('Remove'),
          ),
        ],
      ),
    );
  }

  void _snack(String msg, BuildContext ctx) {
    AppToast.showSnackBar(
        ctx,
        SnackBar(
          content: Text(msg),
          behavior: SnackBarBehavior.floating,
          margin: const EdgeInsets.all(16),
        ));
  }

  // Not wired to any button (unchanged from the old card); kept restyled.
  // ignore: unused_element
  void _showAccountsDialog(BuildContext context, DonorRecord d) {
    showDialog(
      context: context,
      builder: (ctx) => _registryDialog(
        ctx,
        icon: Icons.credit_card_rounded,
        title: '${d.name}\'s Accounts',
        maxWidth: 440,
        body: Column(
          mainAxisSize: MainAxisSize.min,
          children: d.accountNumbers
              .map((acc) => ListTile(
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    leading: Icon(Icons.credit_card_rounded, color: ctx.comfort.warning),
                    title: Text(acc, style: GText.body2(ctx.comfort.textPrimary)),
                    trailing: IconButton(
                      icon: const Icon(GIcons.copy, size: 18),
                      onPressed: () {
                        Clipboard.setData(ClipboardData(text: acc));
                        Navigator.pop(ctx);
                        _snack('Account copied to clipboard', context);
                      },
                    ),
                  ))
              .toList(),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Close')),
        ],
      ),
    );
  }

  // Not wired to any button (unchanged from the old card); kept restyled.
  // ignore: unused_element
  void _confirmDeleteDonor(BuildContext context, DonorRecord donor) {
    showDialog(
      context: context,
      builder: (ctx) => _registryDialog(
        ctx,
        icon: GIcons.warning,
        tone: ctx.comfort.danger,
        title: 'Delete Donor?',
        maxWidth: 440,
        body: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Are you sure you want to delete "${donor.name}"?', style: GText.body2Bold(ctx.comfort.textPrimary)),
            const SizedBox(height: 12),
            Text(
              'This action will remove the donor from the registry and Firestore. Existing donation records will remain but will be unlinked from this donor profile.',
              style: GText.body2(ctx.comfort.textSecondary),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: ctx.comfort.danger, foregroundColor: ctx.comfort.onBrand),
            onPressed: () async {
              await DonationsLocalStorage.deleteDonor(donor.id, donor.branchId);
              if (ctx.mounted) Navigator.pop(ctx);
              if (context.mounted) _snack('Donor "${donor.name}" deleted.', context);
            },
            child: const Text('Delete Permanently'),
          ),
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// EMPTY STATE
// ─────────────────────────────────────────────────────────────────────────────

class _EmptyState extends StatelessWidget {
  final String query;
  const _EmptyState({required this.query});

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(Gsp.sp5),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            GEmptyIllustration(
              query.isNotEmpty ? GEmptyIllustrationKind.search : GEmptyIllustrationKind.finance,
              size: 152,
              fallbackIcon: query.isNotEmpty ? Icons.search_off_rounded : Icons.group_off_rounded,
            ),
            const SizedBox(height: Gsp.sp4),
            Text(
              query.isNotEmpty ? 'No donors match "$query"' : 'No Donors Registered Yet',
              style: GText.body1Bold(c.textPrimary),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: Gsp.sp2),
            Text(
              query.isNotEmpty
                  ? 'Try a different name or phone number'
                  : 'Donors are automatically registered when you add a donation with a phone number.',
              style: GText.body2(c.textSecondary),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// TOGGLE CHIP — used in Add Member dialog
// ─────────────────────────────────────────────────────────────────────────────

class _ToggleChip extends StatelessWidget {
  final String label;
  final IconData icon;
  final bool selected;
  final VoidCallback? onTap;
  const _ToggleChip({required this.label, required this.icon, required this.selected, this.onTap});

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final color = selected ? c.brand : c.border;
    final bg = selected ? c.brand.withValues(alpha: 0.10) : Colors.transparent;
    final fg = selected ? c.brand : c.textSecondary;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: color, width: selected ? 1.5 : 1),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, size: 15, color: fg),
            const SizedBox(width: 6),
            Flexible(
              child: Text(label,
                  overflow: TextOverflow.ellipsis,
                  style: GText.label(fg).copyWith(fontWeight: selected ? FontWeight.w700 : FontWeight.w500)),
            ),
          ],
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// GLOBAL HELPER: Edit Donor Dialog
// ─────────────────────────────────────────────────────────────────────────────
void showEditDonorDialog(BuildContext context, DonorRecord d) {
  final nameCtrl = TextEditingController(text: d.name);
  final phoneCtrl = TextEditingController(text: d.phones.isNotEmpty ? d.phones.first : '');

  // Parse existing account if present
  String accName = '';
  String accNumber = '';
  if (d.accountNumbers.isNotEmpty) {
    final accStr = d.accountNumbers.first;
    if (accStr.contains(' - ')) {
      final parts = accStr.split(' - ');
      accName = parts[0];
      accNumber = parts.sublist(1).join(' - ');
    } else {
      accNumber = accStr;
    }
  }

  final bankNameCtrl = TextEditingController(text: accName);
  final bankCtrl = TextEditingController(text: accNumber);
  final placeCtrl = TextEditingController(text: d.place ?? '');
  final joinedSinceCtrl = TextEditingController(text: d.joinedSince ?? '');
  final balanceCtrl = TextEditingController(text: d.openingBalance > 0 ? d.openingBalance.toStringAsFixed(0) : '');

  showDialog(
    context: context,
    builder: (ctx) => _registryDialog(
      ctx,
      icon: GIcons.edit,
      title: 'Edit Donor',
      subtitle: d.name,
      body: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(controller: nameCtrl, decoration: const InputDecoration(labelText: 'Full Name')),
          const SizedBox(height: 12),
          TextField(
            controller: phoneCtrl,
            keyboardType: TextInputType.phone,
            inputFormatters: [
              FilteringTextInputFormatter.digitsOnly,
              LengthLimitingTextInputFormatter(11),
            ],
            decoration: const InputDecoration(labelText: 'Phone Number (11 digits)'),
          ),
          const SizedBox(height: 12),
          TextField(controller: placeCtrl, decoration: const InputDecoration(labelText: 'Place / City (Optional)')),
          const SizedBox(height: 12),
          TextField(controller: bankNameCtrl, decoration: const InputDecoration(labelText: 'Account Name (Optional)')),
          const SizedBox(height: 12),
          TextField(controller: bankCtrl, decoration: const InputDecoration(labelText: 'Bank Account / IBAN (Optional)')),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: joinedSinceCtrl,
                  readOnly: true,
                  onTap: () async {
                    final dt = await showGmwfDatePicker(
                      context: context,
                      initialDate: DateTime.tryParse(joinedSinceCtrl.text) ?? DateTime.now(),
                      firstDate: DateTime(1980),
                      lastDate: DateTime.now(),
                    );
                    if (dt != null) joinedSinceCtrl.text = DateFormat('yyyy-MM-dd').format(dt);
                  },
                  decoration: const InputDecoration(labelText: 'Joined Since', suffixIcon: Icon(GIcons.calendar, size: 16)),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: TextField(
                  controller: balanceCtrl,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(labelText: 'Historical Total', prefixText: 'PKR '),
                ),
              ),
            ],
          ),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
        FilledButton(
          onPressed: () async {
            if (nameCtrl.text.isEmpty) return;

            final updatedAccounts = <String>[];
            if (bankCtrl.text.isNotEmpty) {
              updatedAccounts.add('${bankNameCtrl.text.isNotEmpty ? '${bankNameCtrl.text} - ' : ''}${bankCtrl.text}');
            }

            final updatedDonor = DonorRecord(
              id: d.id,
              name: nameCtrl.text,
              phones: phoneCtrl.text.isNotEmpty ? [phoneCtrl.text] : [],
              accountNumbers: updatedAccounts,
              address: d.address,
              branchId: d.branchId,
              createdAt: d.createdAt,
              place: placeCtrl.text.trim().isNotEmpty ? placeCtrl.text.trim() : null,
              joinedSince: joinedSinceCtrl.text.trim().isNotEmpty ? joinedSinceCtrl.text.trim() : null,
              openingBalance: double.tryParse(balanceCtrl.text.trim()) ?? 0.0,
            );

            DonationsLocalStorage.saveDonor(updatedDonor);

            // Audit trail for donor edit
            await DonationsLocalStorage.enqueueAuditLog(
              branchId: d.branchId,
              collection: 'donors',
              documentId: d.id,
              action: 'update',
              userId: 'manager',
              username: 'Manager',
              oldData: d.toMap(),
              newData: updatedDonor.toMap(),
              reason: 'Donor profile edited via registry',
            );

            if (ctx.mounted) Navigator.pop(ctx);
            if (context.mounted) {
              AppToast.showSnackBar(context, const SnackBar(content: Text('Donor updated successfully')));
            }
          },
          child: const Text('Save Changes'),
        ),
      ],
    ),
  );
}
