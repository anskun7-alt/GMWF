// lib/pages/server_data_viewer.dart
//
// Server dashboard › System › Data vault: the records saved on this server, by day
// and department. Office ERP kit (2026-12-01): category tabs with counts, stat
// strip, search + day filter, record table and a right-hand panel with the raw record.
// Read only.

import 'package:gmwf/widgets/gmwf_loading.dart';
import 'package:gmwf/utils/quiet_log.dart';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:gmwf/utils/debounced_box_listenable.dart';
import 'package:gmwf_ui/gmwf_ui.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:intl/intl.dart';

import '../services/local_storage_service.dart';
import '../widgets/erp/office_erp.dart';

class ServerDataViewer extends StatefulWidget {
  final String branchId;
  final bool isEmbedded;

  const ServerDataViewer({super.key, required this.branchId, this.isEmbedded = false});

  @override
  State<ServerDataViewer> createState() => _ServerDataViewerState();
}

class _Cat {
  const _Cat(this.id, this.label, this.icon);
  final String id;
  final String label;
  final IconData icon;
}

const _categories = <_Cat>[
  _Cat('all', 'All', GIcons.layers),
  _Cat('dispensary', 'Dispensary', GIcons.dispensary),
  _Cat('madrassa', 'Madrassa', GIcons.madrassa),
  _Cat('school', 'School', GIcons.student),
  _Cat('finance', 'Finance', GIcons.money),
  _Cat('dasterkhwaan', 'Dasterkhwaan', GIcons.kitchen),
  _Cat('system', 'System', GIcons.settings),
  _Cat('failed_outbox', 'Failed to send', GIcons.syncProblem),
];

class _Rec {
  _Rec(this.data, this.category, this.key);
  final Map<String, dynamic> data;
  final String category;
  final String key;
  String get serial => data['serial']?.toString() ?? '';
  String get name => (data['patientName'] ?? data['name'] ?? data['title'] ?? 'Record').toString();
  String get status => (data['status'] ?? 'waiting').toString();
  String get createdAt => (data['createdAt'] ?? data['timestamp'] ?? '').toString();
  String get by {
    final raw = data['performedBy'] ?? data['createdByName'] ?? data['createdBy'] ?? data['doctorName'] ?? data['receptionistName'] ?? data['_senderUsername'] ?? data['userId'];
    final s = raw?.toString().trim() ?? '';
    return s.isEmpty ? 'Unknown' : s;
  }
}

class _ServerDataViewerState extends State<ServerDataViewer> {
  String _selectedDateKey = '';
  int _tab = 0;
  String _query = '';
  String? _selectedKey;
  final _search = TextEditingController();

  @override
  void initState() {
    super.initState();
    _selectedDateKey = DateFormat('yyyy-MM-dd').format(DateTime.now());
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  String _detectCategory(Map<String, dynamic> entry) {
    final qt = (entry['queueType'] ?? entry['category'] ?? entry['type'] ?? '').toString().toLowerCase();
    final dataStr = jsonEncode(entry, toEncodable: (v) => v.toString()).toLowerCase();
    if (qt.contains('madrassa') || dataStr.contains('madrassa') || dataStr.contains('hafiz') || dataStr.contains('tajweed')) return 'madrassa';
    if (qt.contains('school') || dataStr.contains('school') || qt.contains('library')) return 'school';
    if (qt.contains('donation') || qt.contains('finance') || qt.contains('expense') || qt.contains('loan') || dataStr.contains('amount_paid')) return 'finance';
    if (qt.contains('food') || qt.contains('dasterkhwaan') || qt.contains('ration')) return 'dasterkhwaan';
    if (qt.contains('sync') || qt.contains('heartbeat') || qt.contains('system')) return 'system';
    return 'dispensary';
  }

  static String _normalizeDateKey(String raw, [String? createdAt]) {
    final s = raw.trim();
    if (s.length == 6 && RegExp(r'^\d{6}$').hasMatch(s)) {
      final d = int.tryParse(s.substring(0, 2)) ?? 1;
      final m = int.tryParse(s.substring(2, 4)) ?? 1;
      final y = 2000 + (int.tryParse(s.substring(4, 6)) ?? 26);
      return '${y.toString().padLeft(4, '0')}-${m.toString().padLeft(2, '0')}-${d.toString().padLeft(2, '0')}';
    }
    if (s.length >= 10 && RegExp(r'^\d{4}-\d{2}-\d{2}').hasMatch(s)) return s.substring(0, 10);
    if (createdAt != null && createdAt.isNotEmpty) {
      final dt = DateTime.tryParse(createdAt);
      if (dt != null) return DateFormat('yyyy-MM-dd').format(dt);
    }
    return s.isNotEmpty ? s : 'unknown';
  }

  static String _formatDisplayDate(String normDate) {
    final dt = DateTime.tryParse(normDate);
    if (dt == null) return normDate;
    final now = DateTime.now();
    bool same(DateTime a, DateTime b) => a.year == b.year && a.month == b.month && a.day == b.day;
    if (same(dt, now)) return 'Today (${DateFormat('d MMM').format(dt)})';
    if (same(dt, now.subtract(const Duration(days: 1)))) return 'Yesterday (${DateFormat('d MMM').format(dt)})';
    return DateFormat('dd-MM-yyyy').format(dt);
  }

  static String _time(String iso) {
    final t = DateTime.tryParse(iso);
    return t == null ? '' : DateFormat('h:mm:ss a').format(t.toLocal());
  }

  List<Map<String, dynamic>> _failedOutbox() {
    try {
      if (Hive.isBoxOpen('realtime_failed_outbox')) {
        return Hive.box('realtime_failed_outbox').values.whereType<Map>().map((m) => Map<String, dynamic>.from(m)).toList();
      }
    } catch (e, st) { logQuiet(e, st, 'server_data_viewer#1'); }
    return const [];
  }

  @override
  Widget build(BuildContext context) {
    if (!Hive.isBoxOpen(LocalStorageService.entriesBox)) return const GmwfLoading(message: 'Opening the records…');
    final body = ValueListenableBuilder(
      valueListenable: DebouncedBoxListenable.shared(Hive.box(LocalStorageService.entriesBox)),
      builder: (context, _, _) => _page(context),
    );
    if (widget.isEmbedded || OfficeErpOuterHeader.present(context)) return body;
    return Scaffold(backgroundColor: context.comfort.background, body: SafeArea(child: body));
  }

  Widget _page(BuildContext context) {
    final c = context.comfort;
    final failedMode = _categories[_tab].id == 'failed_outbox';
    final source = failedMode ? _failedOutbox() : LocalStorageService.getLocalEntries(widget.branchId);

    // Group by day.
    final grouped = <String, List<Map<String, dynamic>>>{};
    for (final e in source) {
      final dk = _normalizeDateKey(e['dateKey']?.toString() ?? '', (e['createdAt'] ?? e['timestamp'])?.toString());
      grouped.putIfAbsent(dk, () => []).add(e);
    }
    final days = grouped.keys.toList()..sort((a, b) => b.compareTo(a));
    if (days.isNotEmpty && !days.contains(_selectedDateKey)) _selectedDateKey = days.first;

    final dayRecs = [
      for (final (i, e) in (grouped[_selectedDateKey] ?? const <Map<String, dynamic>>[]).indexed)
        _Rec(e, failedMode ? 'failed_outbox' : _detectCategory(e), '${e['serial'] ?? ''}|${e['createdAt'] ?? ''}|$i'),
    ];
    final counts = <String, int>{for (final cat in _categories) cat.id: 0};
    for (final r in dayRecs) {
      counts[r.category] = (counts[r.category] ?? 0) + 1;
    }
    counts['all'] = failedMode ? 0 : dayRecs.length;
    if (!failedMode) counts['failed_outbox'] = _failedOutbox().length;

    final cat = _categories[_tab].id;
    final q = _query.toLowerCase();
    final rows = dayRecs.where((r) {
      if (cat != 'all' && !failedMode && r.category != cat) return false;
      if (q.isEmpty) return true;
      return r.serial.toLowerCase().contains(q) ||
          r.name.toLowerCase().contains(q) ||
          r.by.toLowerCase().contains(q) ||
          (r.data['queueType'] ?? '').toString().toLowerCase().contains(q);
    }).toList();
    final selected = dayRecs.where((r) => r.key == _selectedKey).firstOrNull;
    final done = dayRecs.where((r) => r.status == 'completed' || r.status == 'dispensed').length;
    final people = dayRecs.map((r) => r.by).toSet().length;

    final table = OfficeErpCard(
      toolbar: OfficeErpToolbar(
        search: _search,
        searchHint: 'Search number, name, staff or type',
        onSearch: (v) => setState(() => _query = v.trim()),
        filters: [
          if (days.isNotEmpty)
            OfficeErpFilter<String>(
              label: 'Day',
              value: _selectedDateKey,
              width: 200,
              options: {for (final d in days) d: '${_formatDisplayDate(d)} · ${grouped[d]!.length}'},
              onChanged: (v) => setState(() {
                _selectedDateKey = v;
                _selectedKey = null;
              }),
            ),
        ],
      ),
      child: OfficeErpTable<_Rec>(
        rows: rows,
        rowKey: (r) => r.key,
        selectedKey: _selectedKey,
        minWidth: 720,
        pageSizes: const [50, 100, 200],
        onRowTap: (r) {
          setState(() => _selectedKey = r.key);
          if (!OfficeErp.wide(context)) OfficeErp.showDetail(context, (_) => _panel(r, onClose: null));
        },
        empty: AppEmptyState(
          icon: GIcons.inbox,
          title: source.isEmpty
              ? (failedMode ? 'Nothing failed to send' : 'No data saved on this server yet')
              : (_query.isNotEmpty ? 'No record matches "$_query"' : 'No records in this group for this day'),
          compact: true,
        ),
        columns: [
          OfficeErpColumn(label: 'No.', width: 70, sortValue: (r) => r.serial, cell: (r) => OfficeErpCell.mono(context, r.serial.isEmpty ? '—' : '#${r.serial}', color: c.brand)),
          OfficeErpColumn(label: 'Name', flex: 4, sortValue: (r) => r.name.toLowerCase(), cell: (r) => OfficeErpCell.primary(context, r.name, sub: (r.data['queueType'] ?? '').toString())),
          OfficeErpColumn(
            label: 'Group',
            width: 130,
            hideBelow: 820,
            sortValue: (r) => r.category,
            cell: (r) {
              final k = _categories.firstWhere((x) => x.id == r.category, orElse: () => _categories.first);
              return OfficeErpChip(k.label, icon: k.icon);
            },
          ),
          OfficeErpColumn(label: 'By', flex: 2, hideBelow: 900, sortValue: (r) => r.by.toLowerCase(), cell: (r) => OfficeErpCell.text(context, r.by)),
          OfficeErpColumn(label: 'Time', width: 100, sortValue: (r) => r.createdAt, cell: (r) => OfficeErpCell.text(context, _time(r.createdAt), muted: true)),
          OfficeErpColumn(
            label: 'Status',
            width: 110,
            sortValue: (r) => r.status,
            cell: (r) {
              final ok = r.status == 'completed' || r.status == 'dispensed';
              return OfficeErpChip(r.status, color: ok ? c.success : c.warning);
            },
          ),
        ],
      ),
    );

    return OfficeErpPage(
      title: 'Data vault',
      subtitle: 'Records saved on this server, by day (read only)',
      icon: GIcons.layers,
      breadcrumbs: const ['Server', 'System'],
      tabs: OfficeErpTabs(
        labels: [for (final k in _categories) k.label],
        icons: [for (final k in _categories) k.icon],
        counts: [for (final k in _categories) counts[k.id]],
        selected: _tab,
        onChanged: (i) => setState(() {
          _tab = i;
          _selectedKey = null;
        }),
      ),
      stats: OfficeErpStatStrip([
        OfficeErpStat(label: 'Day', value: days.isEmpty ? '—' : _formatDisplayDate(_selectedDateKey), icon: GIcons.calendar),
        OfficeErpStat(label: 'Records', value: '${dayRecs.length}', icon: GIcons.layers),
        OfficeErpStat(label: 'Completed', value: '$done', color: c.success, icon: GIcons.checkCircle),
        OfficeErpStat(label: 'Staff who saved', value: '$people', icon: GIcons.users),
      ]),
      child: OfficeErpMasterDetail(
        master: table,
        detail: selected == null ? null : _panel(selected, onClose: () => setState(() => _selectedKey = null)),
      ),
    );
  }

  Widget _panel(_Rec r, {required VoidCallback? onClose}) {
    final c = context.comfort;
    final k = _categories.firstWhere((x) => x.id == r.category, orElse: () => _categories.first);
    final ok = r.status == 'completed' || r.status == 'dispensed';
    return OfficeErpDetailPanel(
      title: r.name,
      subtitle: r.serial.isEmpty ? null : '#${r.serial}',
      chips: [OfficeErpChip(k.label, icon: k.icon), OfficeErpChip(r.status, color: ok ? c.success : c.warning)],
      onClose: onClose,
      children: [
        OfficeErpFacts(title: 'Record', facts: [
          ('Type', (r.data['queueType'] ?? r.data['category'] ?? '').toString()),
          ('Saved by', r.by),
          ('Saved at', switch (DateTime.tryParse(r.createdAt)) {
            final t? => DateFormat('dd-MM-yyyy, h:mm:ss a').format(t.toLocal()),
            null => r.createdAt,
          }),
          ('Branch', (r.data['branchId'] ?? '').toString()),
        ]),
        Padding(
          padding: const EdgeInsets.only(top: Gsp.sp4, bottom: Gsp.sp2),
          child: Text('FULL RECORD', style: GText.overline(c.textMuted)),
        ),
        Container(
          padding: const EdgeInsets.all(Gsp.sp3),
          decoration: BoxDecoration(color: c.surfaceSunken, borderRadius: OfficeErp.radius, border: Border.all(color: c.border)),
          child: SelectableText(
            JsonEncoder.withIndent('  ', (v) => v.toString()).convert(r.data),
            style: GText.caption(c.textPrimary).copyWith(fontFamily: 'monospace', height: 1.4),
          ),
        ),
      ],
    );
  }
}
