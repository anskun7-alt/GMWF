// lib/widgets/department_activity_widget.dart
//
// Server dashboard › Department activity. Office ERP kit (2026-12-01, same look as
// the Biometric devices tab): one tab per department, a slim stat strip, a staff
// table and a right-hand panel with the person's recent saved actions.

import 'package:gmwf/widgets/gmwf_loading.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:gmwf/utils/debounced_box_listenable.dart';
import 'package:gmwf_ui/gmwf_ui.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:intl/intl.dart';

import '../services/auto_update_service.dart';
import '../services/local_storage_service.dart';
import 'erp/office_erp.dart';

class _Dept {
  const _Dept(this.id, this.title, this.icon, this.roles);
  final String id;
  final String title;
  final IconData icon;
  final List<String> roles;
}

const _departments = <_Dept>[
  _Dept('dispensary', 'Dispensary & OPD', GIcons.dispensary, ['receptionist', 'doctor', 'dispenser', 'pharmacist', 'supervisor', 'server']),
  _Dept('madrassa', 'Madrassa', GIcons.madrassa, ['teacher', 'faculty', 'madrassa', 'madrassa admin']),
  _Dept('school', 'School & Library', GIcons.student, ['school', 'school admin', 'library']),
  _Dept('finance', 'Finance & Accounts', GIcons.money, ['finance manager', 'finance', 'donations', 'global accounts']),
  _Dept('dasterkhwaan', 'Welfare & Kitchen', GIcons.kitchen, ['dasterkhwaan', 'attendance', 'kitchen']),
];

class _StaffRow {
  _StaffRow(this.user, this.actions);
  final Map<String, dynamic> user;
  final List<Map<String, dynamic>> actions;

  String get uid => (user['uid'] ?? '').toString();
  String get name => (user['name'] ?? user['username'] ?? user['email'] ?? 'Staff user').toString();
  String get role => (user['role'] ?? 'Staff').toString();
  bool get online => user['isOnline'] == true;
  bool get chairman => role.toLowerCase().trim() == 'chairman';
  Map<String, dynamic>? get _dev => user['lastDeviceInfo'] is Map ? Map<String, dynamic>.from(user['lastDeviceInfo'] as Map) : null;
  String get device => (_dev?['deviceSummary'] ?? _dev?['deviceName'] ?? 'Windows PC').toString();
  String get appVersion => (user['appVersion'] ?? _dev?['appVersion'] ?? 'v${AutoUpdateService.currentVersion}').toString();
  String get lastAt => actions.isEmpty ? '' : (actions.first['createdAt'] ?? '').toString();
  String get key => uid.isNotEmpty ? uid : name;
}

String _timeOf(String iso) {
  final t = DateTime.tryParse(iso);
  return t == null ? '' : DateFormat('d MMM, h:mm a').format(t.toLocal());
}

class DepartmentActivityWidget extends StatefulWidget {
  final String branchId;

  const DepartmentActivityWidget({super.key, required this.branchId});

  @override
  State<DepartmentActivityWidget> createState() => _DepartmentActivityWidgetState();
}

class _DepartmentActivityWidgetState extends State<DepartmentActivityWidget> {
  int _tab = 0;
  final _search = TextEditingController();
  String _query = '';
  String _status = 'all';
  String? _selectedKey;
  late Future<List<Map<String, dynamic>>> _usersFuture;

  @override
  void initState() {
    super.initState();
    _usersFuture = _loadUsers();
    if (!Hive.isBoxOpen(LocalStorageService.entriesBox)) {
      LocalStorageService.ensureBoxOpen(LocalStorageService.entriesBox).then((_) {
        if (mounted) setState(() {});
      });
    }
  }

  @override
  void didUpdateWidget(DepartmentActivityWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.branchId != widget.branchId) _usersFuture = _loadUsers();
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<List<Map<String, dynamic>>> _loadUsers() async {
    final local = LocalStorageService.getAllLocalUsers();
    if (local.isNotEmpty) return local;
    try {
      final b = widget.branchId.trim().toLowerCase();
      final QuerySnapshot snap = (b.isEmpty || b == 'all' || b == 'global')
          ? await FirebaseFirestore.instance.collection('users').limit(100).get(const GetOptions(source: Source.serverAndCache))
          : await FirebaseFirestore.instance.collection('branches').doc(b).collection('users').limit(100).get(const GetOptions(source: Source.serverAndCache));
      return snap.docs.map((d) => d.data() as Map<String, dynamic>).toList();
    } catch (_) {
      return LocalStorageService.getAllLocalUsers();
    }
  }

  List<Map<String, dynamic>> _entriesFor(_Dept dept, List<Map<String, dynamic>> entries) {
    return entries.where((e) {
      final role = (e['performedByRole'] ?? e['role'] ?? '').toString().toLowerCase();
      final qt = (e['queueType'] ?? e['category'] ?? '').toString().toLowerCase();
      if (dept.roles.contains(role)) return true;
      return switch (dept.id) {
        'dispensary' => qt.contains('zakat') || qt.contains('general') || qt.contains('dispensary') || qt.contains('patient'),
        'madrassa' => qt.contains('madrassa'),
        'school' => qt.contains('school') || qt.contains('library'),
        'finance' => qt.contains('finance') || qt.contains('donation') || qt.contains('expense'),
        'dasterkhwaan' => qt.contains('food') || qt.contains('dasterkhwaan'),
        _ => false,
      };
    }).toList();
  }

  List<_StaffRow> _staffFor(_Dept dept, List<Map<String, dynamic>> users, List<Map<String, dynamic>> deptEntries) {
    final branch = widget.branchId;
    final rows = <_StaffRow>[];
    for (final u in users) {
      final role = (u['role'] ?? '').toString().toLowerCase();
      final userBranch = (u['branchId'] ?? '').toString();
      if (branch.isNotEmpty && branch != 'all' && userBranch.isNotEmpty && userBranch != 'all' && userBranch != branch) continue;
      if (!dept.roles.contains(role)) continue;
      final uid = (u['uid'] ?? '').toString();
      final name = (u['name'] ?? u['username'] ?? u['email'] ?? '').toString().toLowerCase();
      final acts = deptEntries.where((e) {
        final by = (e['performedBy'] ?? '').toString().toLowerCase();
        final id = (e['userId'] ?? e['performedByUid'] ?? '').toString();
        return (uid.isNotEmpty && id == uid) || (name.isNotEmpty && by.contains(name));
      }).toList()
        ..sort((a, b) => (b['createdAt'] ?? '').toString().compareTo((a['createdAt'] ?? '').toString()));
      rows.add(_StaffRow(u, acts));
    }
    rows.sort((a, b) {
      if (a.chairman != b.chairman) return a.chairman ? -1 : 1;
      return a.name.compareTo(b.name);
    });
    return rows;
  }

  @override
  Widget build(BuildContext context) {
    if (!Hive.isBoxOpen(LocalStorageService.entriesBox)) return const GmwfLoading(message: 'Loading activity…');
    return ValueListenableBuilder(
      valueListenable: DebouncedBoxListenable.shared(Hive.box(LocalStorageService.entriesBox)),
      builder: (context, _, _) => FutureBuilder<List<Map<String, dynamic>>>(
        future: _usersFuture,
        builder: (context, snap) => _page(context, snap.data ?? const []),
      ),
    );
  }

  Widget _page(BuildContext context, List<Map<String, dynamic>> users) {
    final c = context.comfort;
    final entries = LocalStorageService.getLocalEntries(widget.branchId);
    final perDept = [for (final d in _departments) _entriesFor(d, entries)];
    final staffPerDept = [for (final (i, d) in _departments.indexed) _staffFor(d, users, perDept[i])];

    final dept = _departments[_tab];
    final deptEntries = perDept[_tab];
    final staff = staffPerDept[_tab];
    final online = staff.where((s) => s.online).length;
    final linked = staff.fold<int>(0, (n, s) => n + s.actions.length);
    final unlinked = (deptEntries.length - linked).clamp(0, deptEntries.length);

    final q = _query.toLowerCase();
    final visible = staff.where((s) {
      if (_status == 'online' && !s.online) return false;
      if (_status == 'offline' && s.online) return false;
      if (q.isEmpty) return true;
      return s.name.toLowerCase().contains(q) || s.role.toLowerCase().contains(q) || s.device.toLowerCase().contains(q);
    }).toList();
    final selected = staff.where((s) => s.key == _selectedKey).firstOrNull;

    final table = OfficeErpCard(
      toolbar: OfficeErpToolbar(
        search: _search,
        searchHint: 'Search name, role or PC',
        onSearch: (v) => setState(() => _query = v),
        filters: [
          OfficeErpFilter<String>(
            label: 'Status',
            value: _status,
            options: const {'all': 'All', 'online': 'Online', 'offline': 'Offline'},
            onChanged: (v) => setState(() => _status = v),
          ),
        ],
      ),
      child: OfficeErpTable<_StaffRow>(
        rows: visible,
        rowKey: (s) => s.key,
        selectedKey: _selectedKey,
        minWidth: 720,
        onRowTap: (s) {
          setState(() => _selectedKey = s.key);
          if (!OfficeErp.wide(context)) {
            OfficeErp.showDetail(context, (_) => _panel(s, dept, onClose: null));
          }
        },
        empty: AppEmptyState(
          icon: dept.icon,
          title: staff.isEmpty ? 'No staff in this department' : 'No one matches the filter',
          subtitle: deptEntries.isEmpty ? null : '${deptEntries.length} records saved by this department.',
          compact: true,
        ),
        columns: [
          OfficeErpColumn(
            label: 'Name',
            flex: 4,
            sortValue: (s) => s.name.toLowerCase(),
            cell: (s) => OfficeErpCell.primary(context, s.name, sub: s.role.toUpperCase(),
                leading: CircleAvatar(
                  radius: 14,
                  backgroundColor: c.brandSoft,
                  child: s.chairman
                      ? Icon(GIcons.crown, size: 14, color: c.brand)
                      : Text(s.name.isEmpty ? '?' : s.name[0].toUpperCase(), style: GText.label(c.brand)),
                )),
          ),
          OfficeErpColumn(label: 'PC', flex: 3, hideBelow: 820, cell: (s) => OfficeErpCell.text(context, s.device)),
          OfficeErpColumn(label: 'App', width: 80, hideBelow: 900, cell: (s) => OfficeErpCell.mono(context, s.appVersion)),
          OfficeErpColumn(label: 'Actions', width: 80, numeric: true, sortValue: (s) => s.actions.length, cell: (s) => OfficeErpCell.mono(context, '${s.actions.length}')),
          OfficeErpColumn(label: 'Last action', width: 140, sortValue: (s) => s.lastAt, cell: (s) => OfficeErpCell.text(context, _timeOf(s.lastAt), muted: true)),
          OfficeErpColumn(
            label: 'Status',
            width: 96,
            sortValue: (s) => s.online ? 0 : 1,
            cell: (s) => OfficeErpChip(s.online ? 'Online' : 'Offline', color: s.online ? c.success : c.textMuted),
          ),
        ],
      ),
    );

    return OfficeErpPage(
      title: 'Department activity',
      subtitle: 'Staff of each department and what they saved on this server',
      icon: GIcons.flow,
      breadcrumbs: const ['Server', 'Workspace'],
      tabs: OfficeErpTabs(
        labels: [for (final d in _departments) d.title],
        icons: [for (final d in _departments) d.icon],
        counts: [for (final s in staffPerDept) s.length],
        selected: _tab,
        onChanged: (i) => setState(() {
          _tab = i;
          _selectedKey = null;
        }),
      ),
      stats: OfficeErpStatStrip([
        OfficeErpStat(label: 'Staff', value: '${staff.length}', icon: GIcons.users),
        OfficeErpStat(
          label: 'Online now',
          value: '$online',
          color: online > 0 ? c.success : null,
          icon: GIcons.checkCircle,
          onTap: () => setState(() => _status = 'online'),
        ),
        OfficeErpStat(label: 'Records saved', value: '${deptEntries.length}', icon: GIcons.history),
        OfficeErpStat(label: 'Not linked to a person', value: '$unlinked', color: unlinked > 0 ? c.warning : null, icon: GIcons.info),
      ]),
      child: OfficeErpMasterDetail(
        master: table,
        detail: selected == null ? null : _panel(selected, dept, onClose: () => setState(() => _selectedKey = null)),
      ),
    );
  }

  Widget _panel(_StaffRow s, _Dept dept, {required VoidCallback? onClose}) {
    final c = context.comfort;
    final recent = s.actions.take(25).toList();
    return OfficeErpDetailPanel(
      title: s.name,
      subtitle: s.role.toUpperCase(),
      leading: CircleAvatar(
        radius: 20,
        backgroundColor: c.brandSoft,
        child: s.chairman ? Icon(GIcons.crown, color: c.brand) : Text(s.name.isEmpty ? '?' : s.name[0].toUpperCase(), style: GText.body1Bold(c.brand)),
      ),
      chips: [
        OfficeErpChip(s.online ? 'Online' : 'Offline', color: s.online ? c.success : c.textMuted),
        OfficeErpChip(dept.title, icon: dept.icon),
        if (s.chairman) OfficeErpChip('Chairman', color: c.brand, icon: GIcons.crown),
      ],
      onClose: onClose,
      children: [
        OfficeErpFacts(title: 'Session', facts: [
          ('PC', s.device),
          ('App version', s.appVersion),
          ('Records saved', '${s.actions.length}'),
          ('Last action', _timeOf(s.lastAt)),
        ]),
        Padding(
          padding: const EdgeInsets.only(top: Gsp.sp4, bottom: Gsp.sp2),
          child: Text('RECENT ACTIONS', style: GText.overline(c.textMuted)),
        ),
        if (recent.isEmpty)
          Text('Nothing saved by this person yet.', style: GText.body2(c.textMuted))
        else
          Container(
            decoration: BoxDecoration(borderRadius: OfficeErp.radius, border: Border.all(color: c.border)),
            child: Column(children: [
              for (final (i, a) in recent.indexed)
                Container(
                  decoration: BoxDecoration(border: i == 0 ? null : Border(top: BorderSide(color: c.border))),
                  padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3, vertical: Gsp.sp2),
                  child: Row(children: [
                    SizedBox(width: 56, child: Text('#${a['serial'] ?? '—'}', style: GText.label(c.brand))),
                    Expanded(
                      child: Text((a['patientName'] ?? a['name'] ?? a['title'] ?? 'Record').toString(),
                          maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.body2(c.textPrimary)),
                    ),
                    const SizedBox(width: Gsp.sp2),
                    Text(_timeOf((a['createdAt'] ?? '').toString()), style: GText.caption(c.textMuted)),
                  ]),
                ),
            ]),
          ),
      ],
    );
  }
}
