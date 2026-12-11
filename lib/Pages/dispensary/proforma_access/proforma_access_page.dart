// lib/pages/dispensary/proforma_access/proforma_access_page.dart
//
// Dispensary › Proforma per branch (user, 2026-12-02).
// HQ decides which master-proforma medicines each branch sees (infusions and other items used
// in one branch only), adds new medicines with the wizard, and approves branch requests.
// Branch managers and supervisors use the same screen for their own branch.
// Plan: docs/PROFORMA_BRANCH_ACCESS_PLAN_2026-12-02.md
//
// A switch works at once on this PC, over the LAN for the branch, and through the cloud for
// the other branches. Hiding never deletes stock or history.

import 'package:gmwf/utils/quiet_log.dart';
import 'package:gmwf/utils/dispose_after_close.dart';
import 'package:gmwf/widgets/gmwf_dialog.dart';
import 'package:gmwf/widgets/gmwf_select.dart';
import 'package:gmwf/design/components/app_toast.dart' as toast; // the app's notification host
import 'package:flutter/material.dart';
import 'package:gmwf_ui/gmwf_ui.dart';
import 'package:intl/intl.dart';

import '../../../services/branch_desk_settings.dart';
import '../../../services/branch_directory.dart';
import '../../../services/camp_session_service.dart';
import '../../../services/local_storage_service.dart';
import '../../../services/master_proforma_service.dart';
import '../../../services/stock/proforma_branch_access.dart';
import '../../../services/stock/stock_pool.dart';
import '../../../services/stock/stock_reader.dart';
import '../../../widgets/erp/office_erp.dart';
import 'proforma_add_medicine_wizard.dart';

class ProformaAccessPage extends StatefulWidget {
  const ProformaAccessPage({super.key, this.branchId, this.role, this.focusBranch = false, this.onBack});

  /// The branch picked in the shell (only used to put that branch first).
  final String? branchId;
  final String? role;

  /// Opened for ONE branch (Branches management › Medicines): starts on "By medicine"
  /// with the Branch filter on [branchId]. The other branches stay one filter change away.
  final bool focusBranch;

  /// Back button of a standalone (pushed) page; null inside the shell.
  final VoidCallback? onBack;

  @override
  State<ProformaAccessPage> createState() => _ProformaAccessPageState();
}

class _ProformaAccessPageState extends State<ProformaAccessPage> {
  int _tab = 0;
  final _search = TextEditingController();
  String _type = 'All';
  String _view = 'all';
  String _branchView = 'all'; // 'all' or one branch id (By medicine tab)
  String? _selected; // barcode
  String? _selectedRequest;

  late String _role;
  late bool _hq;
  String? _ownBranch;
  List<Map<String, String>> _branches = const [];
  List<Map<String, dynamic>> _items = const [];

  @override
  void initState() {
    super.initState();
    _role = (widget.role ?? '').trim().isEmpty ? LocalStorageService.getActiveUserRole() : widget.role!;
    _hq = ProformaBranchAccess.isHqLevel(_role);
    _ownBranch = ProformaBranchAccess.branchKey(LocalStorageService.getActiveUserBranchId()) ??
        ProformaBranchAccess.branchKey(widget.branchId);
    final focus = widget.focusBranch ? ProformaBranchAccess.placeKey(widget.branchId) : null;
    if (focus != null) {
      _tab = 1;
      _branchView = focus;
    }
    ProformaBranchAccess.revision.addListener(_reload);
    _reload();
  }

  @override
  void dispose() {
    ProformaBranchAccess.revision.removeListener(_reload);
    _search.dispose();
    super.dispose();
  }

  void _reload() {
    if (!mounted) return;
    // A branch whose camps are run separately (Branches management) gets one column per
    // camp ("Karachi · Haji Camp"), each with its own show / hide list.
    final branches = <Map<String, String>>[];
    for (final b in BranchDirectory.list()) {
      final id = b['id'] ?? '';
      final camps = BranchDeskSettings.campsAreSeparate(id)
          ? [for (final p in StockPool.allFor(id)) if (p.camp != null) p.camp!]
          : const <String>[];
      if (camps.isEmpty) {
        branches.add(b);
        continue;
      }
      for (final c in camps) {
        branches.add({
          'id': ProformaBranchAccess.placeKey(id, camp: c) ?? id,
          'name': '${b['name'] ?? id} · ${CampSessionService.getCampLabel(c, id)}',
        });
      }
    }
    final first = ProformaBranchAccess.branchKey(widget.branchId) ?? _ownBranch;
    if (first != null) {
      bool firstOf(Map<String, String> m) => ProformaBranchAccess.branchKey(m['id']) == first;
      branches.sort((a, b) => firstOf(a) == firstOf(b) ? 0 : (firstOf(a) ? -1 : 1));
    }
    // Opened for a branch whose camps are now separate: start on its first camp.
    if (_branchView != 'all' && !branches.any((b) => b['id'] == _branchView)) {
      final camp = branches.where((b) => (b['id'] ?? '').startsWith('$_branchView${ProformaBranchAccess.campSep}'));
      if (camp.isNotEmpty) {
        _branchView = camp.first['id']!;
      } else if (_branchView.contains(ProformaBranchAccess.campSep)) {
        // A camp column, and the camps are run together again: the branch's own column.
        _branchView = ProformaBranchAccess.branchKey(_branchView) ?? 'all';
      }
    }
    // One row per barcode (the catalogue keeps one row per barcode already).
    final seen = <String>{};
    final items = <Map<String, dynamic>>[];
    for (final m in MasterProformaService.getAllProformaItems()) {
      final code = ProformaBranchAccess.barcodeOf(m);
      if (code == null || !seen.add(code)) continue;
      items.add({...m, '_code': code});
    }
    items.sort((a, b) => (a['_code'] as String).compareTo(b['_code'] as String));
    setState(() {
      _branches = branches;
      _items = items;
    });
  }

  String get _me => LocalStorageService.getActiveUsername();

  bool _canChange(String branch) => ProformaBranchAccess.canChangeBranch(_role, _ownBranch, branch);

  String _branchName(String? id) {
    final b = _branches.where((e) => e['id'] == id);
    return b.isEmpty ? (id ?? '') : b.first['name']!;
  }

  String _medName(Map m) => (m['formula'] ?? m['name'] ?? '').toString();

  Map<String, dynamic>? _item(String? code) {
    if (code == null) return null;
    final f = _items.where((m) => m['_code'] == code);
    return f.isEmpty ? null : f.first;
  }

  void _toast(String msg, {VoidCallback? undo}) {
    // The app's own notifications (AppToast), not the plain black Material bar (user, 2026-12-02).
    final failed = msg.startsWith('Could not');
    toast.AppToast.show(
      message: msg,
      kind: failed ? toast.GToastKind.error : toast.GToastKind.success,
      actionLabel: undo == null ? null : 'Undo',
      onAction: undo,
    );
  }

  Future<void> _toggle(String branch, String code, bool show) async {
    if (!_canChange(branch)) return;
    try {
      await ProformaBranchAccess.setHidden(branch: branch, barcodes: [code], hidden: !show, by: _me);
      if (!mounted) return;
      final m = _item(code);
      _toast(
        '${m == null ? code : _medName(m)} ${show ? 'shown' : 'hidden'} for ${_branchName(branch)}.',
        undo: () => ProformaBranchAccess.setHidden(branch: branch, barcodes: [code], hidden: show, by: _me, reason: 'Undo'),
      );
    } catch (e) {
      _toast('Could not save: $e');
    }
  }

  // ── Filtering ──────────────────────────────────────────────────────────────

  List<String> get _types {
    final t = <String>{for (final m in _items) (m['type'] ?? '').toString()}..remove('');
    return ['All', ...(t.toList()..sort())];
  }

  List<Map<String, dynamic>> get _rows {
    final q = _search.text.trim().toLowerCase();
    return _items.where((m) {
      if (_type != 'All' && (m['type'] ?? '') != _type) return false;
      final code = m['_code'] as String;
      if (_view != 'all') {
        // Follows the Branch filter: with one branch picked, "hidden" means hidden THERE.
        final hiddenAnywhere = _shownBranches.any((b) => ProformaBranchAccess.isHidden(b['id'], code));
        if (_view == 'hidden' && !hiddenAnywhere) return false;
        if (_view == 'everywhere' && hiddenAnywhere) return false;
      }
      if (q.isEmpty) return true;
      return _medName(m).toLowerCase().contains(q) ||
          (m['name'] ?? '').toString().toLowerCase().contains(q) ||
          code.contains(q) ||
          MasterProformaService.barcodeMatchesQuery(code, q) || // SYP-401, syp 401
          (m['itemCode'] ?? '').toString().toLowerCase().contains(q);
    }).toList();
  }

  // ── Build ──────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    if (!ProformaBranchAccess.canManage(_role)) {
      return ColoredBox(
        color: c.background,
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(Gsp.sp6),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Icon(GIcons.noAccess, size: 48, color: c.warning),
              const SizedBox(height: Gsp.sp3),
              Text('Proforma per branch', style: GText.h3(c.textPrimary)),
              const SizedBox(height: Gsp.sp2),
              Text('Only HQ, admins, branch managers and supervisors can open this.', style: GText.body2(c.textSecondary)),
            ]),
          ),
        ),
      );
    }

    final pending = ProformaBranchAccess.requests(status: 'pending').where((r) => _hq || r['branch'] == _ownBranch).length;
    final hiddenCount = _branches.fold<int>(0, (n, b) => n + ProformaBranchAccess.hiddenBarcodes(b['id']).length);
    final added = ProformaBranchAccess.addedItems();
    final unsent = ProformaBranchAccess.pendingCount();

    return OfficeErpPage(
      title: 'Proforma per branch',
      subtitle: 'Which medicines each branch sees in its proforma',
      icon: GIcons.catalogue,
      breadcrumbs: const ['Dispensary'],
      onBack: widget.onBack,
      actions: [
        FilledButton.icon(
          onPressed: () async {
            final rows = await showProformaAddMedicineWizard(context, branchId: widget.branchId ?? _ownBranch);
            if (rows != null && rows.isNotEmpty && mounted) {
              _reload();
              _toast('Added ${rows.map((r) => MasterProformaService.displayBarcodeFor(r['barcode']?.toString(), type: r['type']?.toString())).join(', ')} to the proforma.');
            }
          },
          icon: const Icon(GIcons.add, size: 18),
          label: const Text('New medicine'),
        ),
      ],
      tabs: OfficeErpTabs(
        labels: const ['By type', 'By medicine', 'Requests', 'Added medicines', 'Changes'],
        icons: const [GIcons.layers, GIcons.gridView, GIcons.inbox, GIcons.catalogue, GIcons.history],
        counts: [null, null, pending == 0 ? null : pending, added.isEmpty ? null : added.length, null],
        selected: _tab,
        onChanged: (i) => setState(() => _tab = i),
      ),
      stats: OfficeErpStatStrip([
        OfficeErpStat(label: 'Medicines', value: '${_items.length}', icon: GIcons.medicine),
        OfficeErpStat(label: 'Branches', value: '${_branches.length}', icon: GIcons.branch),
        OfficeErpStat(
          label: 'Hidden (branch × medicine)',
          value: '$hiddenCount',
          icon: GIcons.visibilityOff,
          onTap: () => setState(() {
            _tab = 1;
            _view = 'hidden';
          }),
        ),
        OfficeErpStat(
          label: 'Requests waiting',
          value: '$pending',
          icon: GIcons.inbox,
          color: pending > 0 ? c.warning : null,
          onTap: () => setState(() => _tab = 2),
        ),
        OfficeErpStat(
          label: 'Not uploaded yet',
          value: '$unsent',
          icon: unsent > 0 ? GIcons.cloudOff : GIcons.sync,
          caption: unsent > 0 ? 'sent when online' : 'all in the cloud',
          color: unsent > 0 ? c.warning : null,
        ),
      ]),
      banner: _hq
          ? null
          : OfficeErpAllBranchesNotice(
              message: 'You can change ${_branchName(_ownBranch)} only. Other branches are shown for reference.',
            ),
      child: switch (_tab) {
        0 => _typeTab(c),
        1 => _matrixTab(c),
        2 => _requestsTab(c),
        3 => _addedTab(c, added),
        _ => _changesTab(c),
      },
    );
  }

  // ── Tab: By medicine ───────────────────────────────────────────────────────

  /// Branch columns shown in the By medicine table: all, or the one picked in the Branch filter.
  List<Map<String, String>> get _shownBranches =>
      _branchView == 'all' ? _branches : _branches.where((b) => b['id'] == _branchView).toList();

  Widget _matrixTab(GComfortColors c) {
    final rows = _rows;
    final shownBranches = _shownBranches;
    final columns = <OfficeErpColumn<Map<String, dynamic>>>[
      OfficeErpColumn(
        label: 'Code',
        width: 64,
        sortValue: (m) => m['_code'] as String,
        cell: (m) => Text(m['_code'] as String, style: GText.body2(c.textMuted).copyWith(fontFeatures: const [FontFeature.tabularFigures()])),
      ),
      OfficeErpColumn(
        label: 'Medicine',
        flex: 5,
        sortValue: (m) => _medName(m).toLowerCase(),
        cell: (m) => Text(
          '${_medName(m)}  ${(m['dose'] ?? '').toString()}'.trim(),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: GText.body2(c.textPrimary).copyWith(fontWeight: FontWeight.w600),
        ),
      ),
      OfficeErpColumn(
        label: 'Type',
        flex: 2,
        hideBelow: 700,
        sortValue: (m) => (m['type'] ?? '').toString(),
        cell: (m) => Text((m['type'] ?? '').toString(), style: GText.body2(c.textSecondary)),
      ),
      for (final b in shownBranches)
        OfficeErpColumn(
          label: b['name']!,
          width: shownBranches.length == 1 ? 140 : 104,
          sortValue: (m) => ProformaBranchAccess.isHidden(b['id'], m['_code'] as String) ? 0 : 1,
          cell: (m) {
            final code = m['_code'] as String;
            final shown = !ProformaBranchAccess.isHidden(b['id'], code);
            final can = _canChange(b['id']!);
            return Tooltip(
              message: '${shown ? 'Shown' : 'Hidden'} for ${b['name']}${can ? '' : ' (you can change your own branch only)'}',
              child: Switch(
                value: shown,
                onChanged: can ? (v) => _toggle(b['id']!, code, v) : null,
              ),
            );
          },
        ),
    ];

    final table = OfficeErpCard(
      toolbar: OfficeErpToolbar(
        search: _search,
        searchHint: 'Search name, code or barcode',
        onSearch: (_) => setState(() {}),
        filters: [
          OfficeErpFilter<String>(
            label: 'Type',
            value: _type,
            options: {for (final t in _types) t: t},
            onChanged: (v) => setState(() => _type = v),
          ),
          OfficeErpFilter<String>(
            label: 'Show',
            value: _view,
            width: 190,
            options: _branchView == 'all'
                ? const {'all': 'All medicines', 'hidden': 'Hidden somewhere', 'everywhere': 'Shown everywhere'}
                : const {'all': 'All medicines', 'hidden': 'Hidden here', 'everywhere': 'Shown here'},
            onChanged: (v) => setState(() => _view = v),
          ),
          OfficeErpFilter<String>(
            label: 'Branch',
            value: _branches.any((b) => b['id'] == _branchView) ? _branchView : 'all',
            width: 170,
            options: {'all': 'All branches', for (final b in _branches) b['id']!: b['name']!},
            onChanged: (v) => setState(() => _branchView = v),
          ),
        ],
        trailing: [
          OutlinedButton.icon(
            onPressed: rows.isEmpty ? null : () => _bulk(rows),
            icon: const Icon(GIcons.checklist, size: 18),
            label: Text('Change ${rows.length} listed'),
          ),
        ],
      ),
      child: OfficeErpTable<Map<String, dynamic>>(
        columns: columns,
        rows: rows,
        rowKey: (m) => m['_code'] as String,
        selectedKey: _selected,
        minWidth: 520 + 104.0 * shownBranches.length,
        pageSizes: const [50, 100, 200],
        onRowTap: (m) {
          setState(() => _selected = m['_code'] as String);
          if (!OfficeErp.wide(context)) {
            OfficeErp.showDetail(context, (_) => _medicinePanel(c, m['_code'] as String, inSheet: true));
          }
        },
        empty: Padding(
          padding: const EdgeInsets.all(Gsp.sp6),
          child: Text('No medicines match.', style: GText.body2(c.textMuted)),
        ),
      ),
    );

    final sel = _item(_selected);
    return OfficeErpMasterDetail(
      master: table,
      detail: sel == null ? null : _medicinePanel(c, _selected!),
    );
  }

  Future<void> _bulk(List<Map<String, dynamic>> rows) async {
    final editable = _branches.where((b) => _canChange(b['id']!)).toList();
    if (editable.isEmpty) return;
    final picked = <String>{
      if (_branchView != 'all' && editable.any((b) => b['id'] == _branchView)) _branchView else editable.first['id']!,
    };
    bool show = false;
    final reason = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) {
        final c = ctx.comfort;
        return StatefulBuilder(builder: (ctx, setD) {
          return GmwfDialog(
            icon: GIcons.visibility,
            title: 'Change ${rows.length} listed medicines',
            maxWidth: 460,
            body: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Text('The medicines now in the table (search and filters applied).', style: GText.caption(c.textMuted)),
                const SizedBox(height: Gsp.sp3),
                _branchPicker(c, editable, picked, setD),
                const SizedBox(height: Gsp.sp3),
                SegmentedButton<bool>(
                  segments: const [
                    ButtonSegment(value: true, label: Text('Show'), icon: Icon(GIcons.visibility)),
                    ButtonSegment(value: false, label: Text('Hide'), icon: Icon(GIcons.visibilityOff)),
                  ],
                  selected: {show},
                  onSelectionChanged: (s) => setD(() => show = s.first),
                ),
                const SizedBox(height: Gsp.sp3),
                TextField(controller: reason, decoration: const InputDecoration(labelText: 'Reason (optional)')),
                const SizedBox(height: Gsp.sp2),
                Text('Stock and history are kept. Only the proforma list of the branch changes.', style: GText.caption(c.textMuted)),
              ]),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
              GmwfPrimaryButton(
                onPressed: picked.isEmpty ? null : () => Navigator.pop(ctx, true),
                label: show ? 'Show all' : 'Hide all',
              ),
            ],
          );
        });
      },
    );
    final why = reason.text.trim();
    disposeAfterClose([reason]);
    if (ok != true || picked.isEmpty) return;
    var n = 0;
    try {
      for (final b in picked) {
        n += await ProformaBranchAccess.setHidden(
          branch: b,
          barcodes: rows.map((m) => m['_code'] as String),
          hidden: !show,
          by: _me,
          reason: why,
        );
      }
    } catch (e) {
      _toast('Could not save: $e');
      return;
    }
    if (mounted) _toast('$n switch(es) ${show ? 'shown' : 'hidden'} in ${picked.map(_branchName).join(', ')}.');
  }

  /// Tick boxes for the branches a change applies to (only branches this user may change).
  Widget _branchPicker(GComfortColors c, List<Map<String, String>> editable, Set<String> picked, StateSetter setD) {
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Row(children: [
        Expanded(child: Text('BRANCHES', style: GText.overline(c.textMuted))),
        if (editable.length > 1)
          TextButton(
            onPressed: () => setD(() {
              if (picked.length == editable.length) {
                picked.clear();
              } else {
                picked.addAll(editable.map((b) => b['id']!));
              }
            }),
            child: Text(picked.length == editable.length ? 'Clear' : 'Select all'),
          ),
      ]),
      Wrap(spacing: Gsp.sp2, runSpacing: Gsp.sp2, children: [
        for (final b in editable)
          FilterChip(
            label: Text(b['name']!),
            selected: picked.contains(b['id']),
            onSelected: (v) => setD(() => v ? picked.add(b['id']!) : picked.remove(b['id'])),
          ),
      ]),
    ]);
  }

  // ── Tab: By type ───────────────────────────────────────────────────────────
  // One row per medicine type (Tablet, Syrup, Injection, Infusion …), one column per branch:
  // a whole type can be shown or hidden in one branch (click its cell) or in several at once
  // (user, 2026-12-05: "enable or disable a whole type, like all infusions, for one branch or
  // multiple branches"). The single medicine switches stay in the By medicine tab.

  /// Barcodes of every listed medicine of [type].
  List<String> _codesOfType(String type) =>
      [for (final m in _items) if ((m['type'] ?? '').toString() == type) m['_code'] as String];

  Future<void> _setType(String type, Iterable<String> branches, bool show, {String reason = ''}) async {
    final list = branches.where(_canChange).toList();
    if (list.isEmpty) return;
    try {
      final n = await ProformaBranchAccess.setHiddenForType(
        branches: list,
        type: type,
        hidden: !show,
        by: _me,
        reason: reason,
        catalogue: _items,
      );
      if (!mounted) return;
      _toast(
        n == 0
            ? 'All $type were already ${show ? 'shown' : 'hidden'} in ${list.map(_branchName).join(', ')}.'
            : 'All $type ${show ? 'shown' : 'hidden'} in ${list.map(_branchName).join(', ')}.',
        undo: n == 0
            ? null
            : () => ProformaBranchAccess.setHiddenForType(
                  branches: list,
                  type: type,
                  hidden: show,
                  by: _me,
                  reason: 'Undo',
                  catalogue: _items,
                ),
      );
    } catch (e) {
      _toast('Could not save: $e');
    }
  }

  Widget _typeTab(GComfortColors c) {
    final types = _types.where((t) => t != 'All').toList();
    final editable = _branches.where((b) => _canChange(b['id']!)).toList();
    return OfficeErpCard(
      toolbar: Row(children: [
        Icon(GIcons.info, size: 18, color: c.info),
        const SizedBox(width: Gsp.sp2),
        Expanded(
          child: Text(
            'Each card is one type of medicine. Turn a branch OFF to hide that whole type there, ON to show it. '
            'Stock and history are always kept.',
            style: GText.body2(c.textSecondary),
          ),
        ),
        const SizedBox(width: Gsp.sp3),
        FilledButton.icon(
          onPressed: editable.isEmpty || types.isEmpty ? null : () => _typeDialog(types, editable),
          icon: const Icon(GIcons.layers, size: 18),
          label: const Text('Change several branches at once'),
        ),
      ]),
      child: types.isEmpty
          ? Padding(
              padding: const EdgeInsets.all(Gsp.sp6),
              child: Text('No medicines in the proforma yet.', style: GText.body2(c.textMuted)),
            )
          : SingleChildScrollView(
              padding: const EdgeInsets.all(Gsp.sp4),
              child: LayoutBuilder(builder: (context, box) {
                final cols = (box.maxWidth / 360).floor().clamp(1, 4);
                final w = (box.maxWidth - Gsp.sp3 * (cols - 1)) / cols;
                return Wrap(
                  spacing: Gsp.sp3,
                  runSpacing: Gsp.sp3,
                  children: [for (final t in types) SizedBox(width: w, child: _typeCard(c, t))],
                );
              }),
            ),
    );
  }

  /// One type: its name and size, then one row per branch with a labelled switch.
  Widget _typeCard(GComfortColors c, String type) {
    final codes = _codesOfType(type);
    return Container(
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: OfficeErp.radius,
        border: Border.all(color: c.border),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(Gsp.sp4, Gsp.sp3, Gsp.sp3, Gsp.sp2),
          child: Row(children: [
            Container(
              width: 34,
              height: 34,
              decoration: BoxDecoration(color: c.brand.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(8)),
              child: Icon(GIcons.medicine, size: 18, color: c.brand),
            ),
            const SizedBox(width: Gsp.sp3),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(type, style: GText.body1Bold(c.textPrimary)),
                Text('${codes.length} medicine${codes.length == 1 ? '' : 's'}', style: GText.caption(c.textMuted)),
              ]),
            ),
            TextButton.icon(
              onPressed: () => setState(() {
                _type = type;
                _tab = 1;
              }),
              icon: const Icon(GIcons.listView, size: 16),
              label: const Text('See list'),
            ),
          ]),
        ),
        Divider(height: 1, color: c.border),
        for (final b in _branches) _typeBranchRow(c, type, codes, b),
        const SizedBox(height: Gsp.sp1),
      ]),
    );
  }

  Widget _typeBranchRow(GComfortColors c, String type, List<String> codes, Map<String, String> b) {
    final total = codes.length;
    final hidden = codes.where((x) => ProformaBranchAccess.isHidden(b['id'], x)).length;
    final can = _canChange(b['id']!);
    final allShown = hidden == 0;
    final (String status, Color tone, IconData icon) = allShown
        ? ('Shown', c.success, GIcons.visibility)
        : hidden == total
            ? ('Hidden', c.danger, GIcons.visibilityOff)
            : ('${total - hidden} of $total shown', c.warning, GIcons.visibility);
    return Padding(
      padding: const EdgeInsets.fromLTRB(Gsp.sp4, Gsp.sp1, Gsp.sp2, Gsp.sp1),
      child: Row(children: [
        Expanded(child: Text(b['name']!, overflow: TextOverflow.ellipsis, style: GText.body2(c.textPrimary))),
        Icon(icon, size: 16, color: tone),
        const SizedBox(width: 6),
        Text(status, style: GText.body2(tone).copyWith(fontWeight: FontWeight.w600)),
        const SizedBox(width: Gsp.sp2),
        Switch(
          value: allShown,
          // ON = every medicine of this type shown; turning it on from "some hidden" shows all.
          onChanged: can ? (v) => _setType(type, [b['id']!], v) : null,
        ),
        if (!can)
          Padding(
            padding: const EdgeInsets.only(left: 4),
            child: Text('view only', style: GText.caption(c.textMuted)),
          ),
      ]),
    );
  }
  Future<void> _typeDialog(List<String> types, List<Map<String, String>> editable) async {
    String type = types.contains('Infusion') ? 'Infusion' : types.first;
    final picked = <String>{};
    bool show = false;
    final reason = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) {
        final c = ctx.comfort;
        return StatefulBuilder(builder: (ctx, setD) {
          final count = _codesOfType(type).length;
          return GmwfDialog(
            icon: GIcons.visibility,
            title: 'Show or hide a whole type',
            maxWidth: 500,
            body: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: GmwfSelect<String>(
                    label: 'Type',
                    value: type,
                    height: 44,
                    items: [for (final t in types) GmwfSelectItem(t, t, count: _codesOfType(t).length)],
                    onChanged: (v) => setD(() => type = v),
                  ),
                ),
                const SizedBox(height: Gsp.sp3),
                _branchPicker(c, editable, picked, setD),
                const SizedBox(height: Gsp.sp3),
                SegmentedButton<bool>(
                  segments: const [
                    ButtonSegment(value: true, label: Text('Show'), icon: Icon(GIcons.visibility)),
                    ButtonSegment(value: false, label: Text('Hide'), icon: Icon(GIcons.visibilityOff)),
                  ],
                  selected: {show},
                  onSelectionChanged: (s) => setD(() => show = s.first),
                ),
                const SizedBox(height: Gsp.sp3),
                TextField(controller: reason, decoration: const InputDecoration(labelText: 'Reason (optional)')),
                const SizedBox(height: Gsp.sp2),
                Text(
                  '$count medicine(s) of this type. One medicine can still be shown again later in By medicine. '
                  'Stock and history are kept.',
                  style: GText.caption(c.textMuted),
                ),
              ]),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
              GmwfPrimaryButton(
                onPressed: picked.isEmpty ? null : () => Navigator.pop(ctx, true),
                label: '${show ? 'Show' : 'Hide'} in ${picked.length} branch${picked.length == 1 ? '' : 'es'}',
              ),
            ],
          );
        });
      },
    );
    final why = reason.text.trim();
    disposeAfterClose([reason]);
    if (ok != true || picked.isEmpty) return;
    await _setType(type, picked, show, reason: why);
  }

  /// Stock of [code] on the shelf in each pool of [branch] (read-only).
  double _stockIn(String branch, String code) {
    double sum = 0;
    try {
      for (final pool in StockPool.allFor(branch)) {
        for (final b in StockReader.batches(pool)) {
          if (ProformaBranchAccess.barcodeOf(b) == code) {
            final q = StockReader.qty(b);
            if (q > 0) sum += q;
          }
        }
      }
    } catch (e, st) { logQuiet(e, st, 'proforma_access_page#1'); }
    return sum;
  }

  String _when(Object? iso) {
    final d = DateTime.tryParse((iso ?? '').toString());
    return d == null ? '' : DateFormat('dd-MM-yyyy, h:mm a').format(d.toLocal());
  }

  Widget _medicinePanel(GComfortColors c, String code, {bool inSheet = false}) {
    final m = _item(code);
    if (m == null) return const SizedBox.shrink();
    return StatefulBuilder(builder: (context, setP) {
      return ValueListenableBuilder<int>(
        valueListenable: ProformaBranchAccess.revision,
        builder: (context, _, _) => OfficeErpDetailPanel(
          title: _medName(m),
          subtitle: '${(m['dose'] ?? '').toString()} · ${(m['type'] ?? '').toString()}',
          chips: [
            OfficeErpChip('Barcode ${MasterProformaService.displayBarcodeFor(code, type: m['type']?.toString())}', icon: GIcons.qr),
            if (m['addedFromProformaAccess'] == true) OfficeErpChip('Added by HQ', color: c.info),
          ],
          onClose: inSheet ? () => Navigator.of(context).pop() : () => setState(() => _selected = null),
          children: [
            OfficeErpFacts(title: 'Medicine', facts: [
              ('Item code', (m['itemCode'] ?? m['code'] ?? '').toString()),
              ('Form', (m['type'] ?? '').toString()),
              ('Dose', (m['dose'] ?? '').toString()),
              if ((m['kind'] ?? '').toString().isNotEmpty) ('Kind', m['kind'].toString()),
              ('Default price', 'Rs ${(m['defaultPrice'] ?? 0).toString()}'),
              if ((m['packBarcode'] ?? '').toString().isNotEmpty) ('Pack barcode', m['packBarcode'].toString()),
            ]),
            Padding(
              padding: const EdgeInsets.only(top: Gsp.sp4, bottom: Gsp.sp2),
              child: Text('BRANCHES', style: GText.overline(c.textMuted)),
            ),
            for (final b in _branches) _branchRow(c, b, code),
          ],
        ),
      );
    });
  }

  Widget _branchRow(GComfortColors c, Map<String, String> b, String code) {
    final shown = !ProformaBranchAccess.isHidden(b['id'], code);
    final cell = ProformaBranchAccess.cell(b['id']!, code);
    final stock = _stockIn(b['id']!, code);
    final can = _canChange(b['id']!);
    final last = cell == null
        ? (ProformaBranchAccess.hiddenByDefault(b['id'], code) ? 'Hidden by default (added for another branch)' : 'Never changed')
        : '${cell['hidden'] == true ? 'Hidden' : 'Shown'} by ${cell['by'] ?? '?'} · ${_when(cell['at'])}';
    return Container(
      margin: const EdgeInsets.only(bottom: Gsp.sp2),
      padding: const EdgeInsets.fromLTRB(Gsp.sp3, Gsp.sp2, Gsp.sp1, Gsp.sp2),
      decoration: BoxDecoration(borderRadius: OfficeErp.radius, border: Border.all(color: c.border)),
      child: Row(children: [
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(b['name']!, style: GText.body1Bold(c.textPrimary)),
            Text(
              'On shelf: ${stock == stock.roundToDouble() ? stock.toInt() : stock.toStringAsFixed(1)}${(!shown && stock > 0) ? ' (kept, not listed)' : ''}',
              style: GText.caption((!shown && stock > 0) ? c.warning : c.textSecondary),
            ),
            Text(last, style: GText.caption(c.textMuted)),
          ]),
        ),
        Switch(value: shown, onChanged: can ? (v) => _toggle(b['id']!, code, v) : null),
      ]),
    );
  }

  // ── Tab: Requests ──────────────────────────────────────────────────────────

  Widget _requestsTab(GComfortColors c) {
    final list = ProformaBranchAccess.requests().where((r) => _hq || r['branch'] == _ownBranch).toList();
    final table = OfficeErpCard(
      title: 'Requests from branches',
      subtitle: 'A branch asked to see a medicine hidden for it. Approving shows it for that branch.',
      child: OfficeErpTable<Map<String, dynamic>>(
        rows: list,
        rowKey: (r) => r['id'].toString(),
        selectedKey: _selectedRequest,
        onRowTap: (r) {
          setState(() => _selectedRequest = r['id'].toString());
          if (!OfficeErp.wide(context)) {
            OfficeErp.showDetail(context, (_) => _requestPanel(c, r, inSheet: true));
          }
        },
        empty: Padding(padding: const EdgeInsets.all(Gsp.sp6), child: Text('No requests yet.', style: GText.body2(c.textMuted))),
        columns: [
          OfficeErpColumn(label: 'Requested', flex: 2, sortValue: (r) => (r['requestedAt'] ?? '').toString(), cell: (r) => Text(_when(r['requestedAt']), style: GText.body2(c.textSecondary))),
          OfficeErpColumn(label: 'Branch', flex: 2, sortValue: (r) => (r['branch'] ?? '').toString(), cell: (r) => Text(_branchName(r['branch']?.toString()), style: GText.body2(c.textPrimary))),
          OfficeErpColumn(
            label: 'Medicine',
            flex: 4,
            sortValue: (r) => (r['name'] ?? '').toString(),
            cell: (r) => Text('${MasterProformaService.displayBarcode(r['barcode']?.toString(), r['type']?.toString())} · ${r['name']} ${r['dose'] ?? ''}', maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.body2(c.textPrimary)),
          ),
          OfficeErpColumn(label: 'By', flex: 2, hideBelow: 800, cell: (r) => Text((r['requestedBy'] ?? '').toString(), style: GText.body2(c.textSecondary))),
          OfficeErpColumn(label: 'Status', width: 110, sortValue: (r) => (r['status'] ?? '').toString(), cell: (r) => _statusChip(c, r['status']?.toString())),
        ],
      ),
    );
    final sel = list.where((r) => r['id'] == _selectedRequest);
    return OfficeErpMasterDetail(master: table, detail: sel.isEmpty ? null : _requestPanel(c, sel.first));
  }

  Widget _statusChip(GComfortColors c, String? s) => switch (s) {
        'approved' => OfficeErpChip('Approved', color: c.success),
        'rejected' => OfficeErpChip('Rejected', color: c.danger),
        _ => OfficeErpChip('Waiting', color: c.warning),
      };

  Widget _requestPanel(GComfortColors c, Map<String, dynamic> r, {bool inSheet = false}) {
    final can = r['status'] == 'pending' && _canChange(r['branch'].toString());
    Future<void> decide(bool approve) async {
      final note = TextEditingController();
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => GmwfDialog(
          icon: approve ? GIcons.check : GIcons.close,
          tone: approve ? null : ctx.comfort.danger,
          title: approve ? 'Approve request' : 'Reject request',
          maxWidth: 440,
          body: TextField(controller: note, maxLines: 2, decoration: const InputDecoration(labelText: 'Note (optional, kept in the audit)')),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            GmwfPrimaryButton(label: approve ? 'Approve' : 'Reject', danger: !approve, onPressed: () => Navigator.pop(ctx, true)),
          ],
        ),
      );
      final text = note.text.trim();
      disposeAfterClose([note]);
      if (ok != true) return;
      await ProformaBranchAccess.decideRequest(id: r['id'].toString(), approve: approve, by: _me, note: text);
      if (!mounted) return;
      if (inSheet) Navigator.of(context).pop();
      _toast(approve ? '${r['name']} is now shown for ${_branchName(r['branch']?.toString())}.' : 'Request rejected.');
    }

    return OfficeErpDetailPanel(
      title: '${r['name']} ${r['dose'] ?? ''}'.trim(),
      subtitle: '${_branchName(r['branch']?.toString())} · barcode ${MasterProformaService.displayBarcodeFor(r['barcode']?.toString(), type: r['type']?.toString())}',
      chips: [_statusChip(c, r['status']?.toString())],
      onClose: inSheet ? () => Navigator.of(context).pop() : () => setState(() => _selectedRequest = null),
      actions: can
          ? [
              FilledButton.icon(onPressed: () => decide(true), icon: const Icon(GIcons.check, size: 18), label: const Text('Approve')),
              OutlinedButton.icon(onPressed: () => decide(false), icon: const Icon(GIcons.close, size: 18), label: const Text('Reject')),
            ]
          : const [],
      children: [
        OfficeErpFacts(title: 'Request', facts: [
          ('Asked by', (r['requestedBy'] ?? '').toString()),
          ('When', _when(r['requestedAt'])),
          ('Why', (r['note'] ?? '').toString()),
        ]),
        if (r['status'] != 'pending')
          OfficeErpFacts(title: 'Decision', facts: [
            ('Decision', r['status'] == 'approved' ? 'Approved' : 'Rejected'),
            ('By', (r['decidedBy'] ?? '').toString()),
            ('When', _when(r['decidedAt'])),
            ('Note', (r['decisionNote'] ?? '').toString()),
          ]),
      ],
    );
  }

  // ── Tab: Added medicines ───────────────────────────────────────────────────

  Widget _addedTab(GComfortColors c, List<Map<String, dynamic>> added) {
    return OfficeErpCard(
      title: 'Medicines added from this screen',
      subtitle: 'They reach every branch; each branch sees them only where they are switched on.',
      child: OfficeErpTable<Map<String, dynamic>>(
        rows: added,
        rowKey: (m) => m['barcode'].toString(),
        empty: Padding(padding: const EdgeInsets.all(Gsp.sp6), child: Text('None yet. Use "New medicine".', style: GText.body2(c.textMuted))),
        onRowTap: (m) => setState(() {
          _tab = 0;
          _search.text = m['barcode'].toString();
          _selected = m['barcode'].toString();
        }),
        columns: [
          OfficeErpColumn(label: 'Code', width: 84, sortValue: (m) => m['barcode'].toString(), cell: (m) => Text(MasterProformaService.displayBarcode(m['barcode'].toString(), m['type']?.toString()), maxLines: 1, style: GText.body2(c.textMuted))),
          OfficeErpColumn(label: 'Medicine', flex: 4, sortValue: (m) => _medName(m), cell: (m) => Text('${_medName(m)} ${m['dose'] ?? ''}', style: GText.body2(c.textPrimary))),
          OfficeErpColumn(label: 'Form', flex: 2, cell: (m) => Text((m['type'] ?? '').toString(), style: GText.body2(c.textSecondary))),
          OfficeErpColumn(label: 'Kind', flex: 2, hideBelow: 800, cell: (m) => Text((m['kind'] ?? '').toString(), style: GText.body2(c.textSecondary))),
          OfficeErpColumn(label: 'Added by', flex: 2, hideBelow: 900, cell: (m) => Text((m['addedBy'] ?? '').toString(), style: GText.body2(c.textSecondary))),
          OfficeErpColumn(label: 'When', flex: 2, sortValue: (m) => (m['addedAt'] ?? '').toString(), cell: (m) => Text(_when(m['addedAt']), style: GText.body2(c.textSecondary))),
        ],
      ),
    );
  }

  // ── Tab: Changes ───────────────────────────────────────────────────────────

  Widget _changesTab(GComfortColors c) {
    final log = ProformaBranchAccess.changeLog(branch: _hq ? null : _ownBranch);
    String medicine(Object? code) {
      final m = _item(code?.toString());
      return m == null ? (code ?? '').toString() : '${MasterProformaService.displayBarcodeFor(code?.toString(), type: m['type']?.toString())} · ${_medName(m)} ${m['dose'] ?? ''}';
    }

    return OfficeErpCard(
      title: 'Change history',
      subtitle: 'Who showed, hid, requested, approved or added what, and when.',
      child: OfficeErpTable<Map<String, dynamic>>(
        rows: log,
        rowKey: (e) => '${e['at']}|${e['branch']}|${e['barcode']}|${e['action']}',
        empty: Padding(padding: const EdgeInsets.all(Gsp.sp6), child: Text('No changes yet.', style: GText.body2(c.textMuted))),
        columns: [
          OfficeErpColumn(label: 'When', flex: 2, sortValue: (e) => (e['at'] ?? '').toString(), cell: (e) => Text(_when(e['at']), style: GText.body2(c.textSecondary))),
          OfficeErpColumn(label: 'Branch', flex: 2, cell: (e) => Text((e['branch'] ?? '').toString().isEmpty ? 'All' : _branchName(e['branch'].toString()), style: GText.body2(c.textPrimary))),
          OfficeErpColumn(label: 'Medicine', flex: 4, cell: (e) => Text(medicine(e['barcode']), maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.body2(c.textPrimary))),
          OfficeErpColumn(label: 'Change', flex: 2, sortValue: (e) => (e['action'] ?? '').toString(), cell: (e) => Text((e['action'] ?? '').toString(), style: GText.body2(c.textPrimary))),
          OfficeErpColumn(label: 'By', flex: 2, cell: (e) => Text((e['by'] ?? '').toString(), style: GText.body2(c.textSecondary))),
          OfficeErpColumn(label: 'Note', flex: 3, hideBelow: 1000, cell: (e) => Text((e['note'] ?? '').toString(), maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.caption(c.textMuted))),
        ],
      ),
    );
  }
}
