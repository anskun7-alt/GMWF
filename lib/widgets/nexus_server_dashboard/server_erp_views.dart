// lib/widgets/nexus_server_dashboard/server_erp_views.dart
//
// Server dashboard tabs on the Office ERP kit (2026-12-01), the same look as the
// Biometric devices / Python engine tabs: tabs, slim stat strip, toolbar, dense
// table and a right-hand record panel. Colours come from gmwf_ui (the user's theme).
//
//   ServerDevicesView    Workspace › Connected devices (desks + LAN hardware)
//   ServerUsersView      Workspace › Users & sessions (one row per person)
//   ServerResourcesView  Observability › Resource monitoring
//   ServerLogsView       Observability › System logs
//   ServerNetworkView    Observability › Network & interfaces

import 'package:gmwf/design/components/app_toast.dart' as toast; // the app's notifications
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:gmwf_ui/gmwf_ui.dart';
import 'package:intl/intl.dart';

import '../erp/office_erp.dart';
import '../lan_hardware_status_widget.dart';
import 'nexus_activity_stream.dart';
import 'nexus_devices_table.dart';

// ── shared helpers ──────────────────────────────────────────────────────────

enum _Presence { online, idle, offline }

_Presence _presenceOf(DateTime lastActive) {
  final m = DateTime.now().difference(lastActive).inMinutes;
  if (m < 2) return _Presence.online;
  if (m < 10) return _Presence.idle;
  return _Presence.offline;
}

String _presenceLabel(_Presence p) => switch (p) {
      _Presence.online => 'Online',
      _Presence.idle => 'Idle',
      _Presence.offline => 'Offline',
    };

Color _presenceColor(BuildContext context, _Presence p) {
  final c = context.comfort;
  return switch (p) {
    _Presence.online => c.success,
    _Presence.idle => c.warning,
    _Presence.offline => c.textMuted,
  };
}

String _ago(DateTime t) {
  final d = DateTime.now().difference(t);
  if (d.inSeconds < 15) return 'Just now';
  if (d.inSeconds < 60) return '${d.inSeconds} s ago';
  if (d.inMinutes < 60) return '${d.inMinutes} min ago';
  if (d.inHours < 24) return '${d.inHours} h ago';
  return DateFormat('d MMM, h:mm a').format(t);
}

Widget _avatar(BuildContext context, String name, {double radius = 14}) {
  final c = context.comfort;
  return CircleAvatar(
    radius: radius,
    backgroundColor: c.brandSoft,
    child: Text(name.isEmpty ? '?' : name[0].toUpperCase(), style: GText.label(c.brand)),
  );
}

void _copy(BuildContext context, String text, String what) {
  Clipboard.setData(ClipboardData(text: text));
  toast.AppToast.fromSnackBar(SnackBar(content: Text('$what copied'), duration: const Duration(seconds: 2)));
}

// ─────────────────────────────────────────────────────────────────────────────
// Connected devices
// ─────────────────────────────────────────────────────────────────────────────

class ServerDevicesView extends StatefulWidget {
  const ServerDevicesView({super.key, required this.devices});
  final List<NexusDeviceItem> devices;

  @override
  State<ServerDevicesView> createState() => _ServerDevicesViewState();
}

class _ServerDevicesViewState extends State<ServerDevicesView> {
  int _tab = 0;
  final _search = TextEditingController();
  String _query = '';
  String _status = 'all';
  String? _selectedId;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final all = widget.devices;
    int count(_Presence p) => all.where((d) => _presenceOf(d.lastActive) == p).length;
    final online = count(_Presence.online), idle = count(_Presence.idle), offline = count(_Presence.offline);

    final q = _query.toLowerCase();
    final rows = all.where((d) {
      if (_status != 'all' && _presenceLabel(_presenceOf(d.lastActive)).toLowerCase() != _status) return false;
      if (q.isEmpty) return true;
      return d.name.toLowerCase().contains(q) || d.ipAddress.contains(q) || d.role.toLowerCase().contains(q) || d.osName.toLowerCase().contains(q);
    }).toList();
    final selected = all.where((d) => d.id == _selectedId).firstOrNull;

    final desks = OfficeErpCard(
      toolbar: OfficeErpToolbar(
        search: _search,
        searchHint: 'Search name, IP, role or system',
        onSearch: (v) => setState(() => _query = v),
        filters: [
          OfficeErpFilter<String>(
            label: 'Status',
            value: _status,
            options: const {'all': 'All', 'online': 'Online', 'idle': 'Idle', 'offline': 'Offline'},
            onChanged: (v) => setState(() => _status = v),
          ),
        ],
      ),
      child: OfficeErpTable<NexusDeviceItem>(
        rows: rows,
        rowKey: (d) => d.id,
        selectedKey: _selectedId,
        minWidth: 760,
        onRowTap: (d) {
          setState(() => _selectedId = d.id);
          if (!OfficeErp.wide(context)) OfficeErp.showDetail(context, (_) => _panel(d, onClose: null));
        },
        empty: AppEmptyState(
          icon: GIcons.desktop,
          title: all.isEmpty ? 'No desk is connected yet' : 'No desk matches the filter',
          subtitle: all.isEmpty ? 'Desks on this network connect here when they start.' : null,
          compact: true,
        ),
        columns: [
          OfficeErpColumn(
            label: 'Desk',
            flex: 4,
            sortValue: (d) => d.name.toLowerCase(),
            cell: (d) => OfficeErpCell.primary(context, d.name, sub: d.role.toUpperCase(), leading: _avatar(context, d.name)),
          ),
          OfficeErpColumn(label: 'IP address', flex: 2, sortValue: (d) => d.ipAddress, cell: (d) => OfficeErpCell.mono(context, d.ipAddress)),
          OfficeErpColumn(label: 'System', flex: 2, hideBelow: 900, cell: (d) => OfficeErpCell.text(context, d.osName)),
          OfficeErpColumn(label: 'App', width: 80, hideBelow: 820, sortValue: (d) => d.appVersion, cell: (d) => OfficeErpCell.mono(context, d.appVersion)),
          OfficeErpColumn(label: 'Messages', width: 90, numeric: true, sortValue: (d) => d.messagesCount, cell: (d) => OfficeErpCell.mono(context, '${d.messagesCount}')),
          OfficeErpColumn(label: 'Last seen', width: 110, sortValue: (d) => d.lastActive, cell: (d) => OfficeErpCell.text(context, _ago(d.lastActive), muted: true)),
          OfficeErpColumn(
            label: 'Status',
            width: 90,
            sortValue: (d) => _presenceOf(d.lastActive).index,
            cell: (d) {
              final p = _presenceOf(d.lastActive);
              return OfficeErpChip(_presenceLabel(p), color: _presenceColor(context, p));
            },
          ),
        ],
      ),
    );

    return OfficeErpPage(
      title: 'Connected devices',
      subtitle: 'Desks linked to this server, and LAN hardware',
      icon: GIcons.desktop,
      breadcrumbs: const ['Server', 'Workspace'],
      tabs: OfficeErpTabs(
        labels: const ['Desks', 'LAN hardware'],
        icons: const [GIcons.desktop, GIcons.network],
        counts: [all.length, null],
        selected: _tab,
        onChanged: (i) => setState(() => _tab = i),
      ),
      stats: _tab == 0
          ? OfficeErpStatStrip([
              OfficeErpStat(label: 'Desks', value: '${all.length}', icon: GIcons.desktop, onTap: () => setState(() => _status = 'all')),
              OfficeErpStat(label: 'Online', value: '$online', color: c.success, icon: GIcons.checkCircle, onTap: () => setState(() => _status = 'online')),
              OfficeErpStat(label: 'Idle', value: '$idle', color: idle > 0 ? c.warning : null, icon: GIcons.time, onTap: () => setState(() => _status = 'idle')),
              OfficeErpStat(label: 'Offline', value: '$offline', color: offline > 0 ? c.danger : null, icon: GIcons.cloudOff, onTap: () => setState(() => _status = 'offline')),
            ])
          : null,
      child: _tab == 0
          ? OfficeErpMasterDetail(
              master: desks,
              detail: selected == null ? null : _panel(selected, onClose: () => setState(() => _selectedId = null)),
            )
          : const LanHardwareStatusWidget(),
    );
  }

  Widget _panel(NexusDeviceItem d, {required VoidCallback? onClose}) {
    final p = _presenceOf(d.lastActive);
    return OfficeErpDetailPanel(
      title: d.name,
      subtitle: d.role.toUpperCase(),
      leading: _avatar(context, d.name, radius: 20),
      chips: [OfficeErpChip(_presenceLabel(p), color: _presenceColor(context, p))],
      onClose: onClose,
      actions: [
        OutlinedButton.icon(
          onPressed: () => _copy(context, d.ipAddress, 'IP address'),
          icon: const Icon(GIcons.copy, size: 16),
          label: const Text('Copy IP'),
        ),
      ],
      children: [
        OfficeErpFacts(title: 'Desk', facts: [
          ('Role', d.role),
          ('IP address', d.ipAddress),
          ('System', d.osName),
          ('App version', d.appVersion),
        ]),
        OfficeErpFacts(title: 'Link', facts: [
          ('Last seen', _ago(d.lastActive)),
          ('Messages', '${d.messagesCount}'),
          ('Link id', d.id),
        ]),
      ],
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Users & sessions (one row per person; the desks they use are in the panel)
// ─────────────────────────────────────────────────────────────────────────────

class _Person {
  _Person(this.name, this.role);
  final String name;
  final String role;
  final List<NexusDeviceItem> desks = [];
  String get key => '${name.toLowerCase()}|${role.toLowerCase()}';
  DateTime get lastActive => desks.map((d) => d.lastActive).reduce((a, b) => a.isAfter(b) ? a : b);
  int get messages => desks.fold(0, (n, d) => n + d.messagesCount);
}

class ServerUsersView extends StatefulWidget {
  const ServerUsersView({super.key, required this.devices, required this.branchDisplay});
  final List<NexusDeviceItem> devices;
  final String branchDisplay;

  @override
  State<ServerUsersView> createState() => _ServerUsersViewState();
}

class _ServerUsersViewState extends State<ServerUsersView> {
  final _search = TextEditingController();
  String _query = '';
  String _role = '';
  String? _selectedKey;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  List<_Person> _people() {
    final map = <String, _Person>{};
    for (final d in widget.devices) {
      final p = _Person(d.name, d.role);
      map.putIfAbsent(p.key, () => p).desks.add(d);
    }
    return map.values.toList();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final people = _people();
    final roles = {for (final p in people) p.role.toLowerCase(): p.role};
    final onlineNow = people.where((p) => _presenceOf(p.lastActive) == _Presence.online).length;
    final multiDesk = people.where((p) => p.desks.length > 1).length;

    final q = _query.toLowerCase();
    final rows = people.where((p) {
      if (_role.isNotEmpty && p.role.toLowerCase() != _role) return false;
      if (q.isEmpty) return true;
      return p.name.toLowerCase().contains(q) || p.role.toLowerCase().contains(q) || p.desks.any((d) => d.ipAddress.contains(q));
    }).toList();
    final selected = people.where((p) => p.key == _selectedKey).firstOrNull;

    final table = OfficeErpCard(
      toolbar: OfficeErpToolbar(
        search: _search,
        searchHint: 'Search name, role or IP',
        onSearch: (v) => setState(() => _query = v),
        filters: [
          OfficeErpFilter<String>(
            label: 'Role',
            value: _role,
            width: 180,
            options: {'': 'All roles', for (final e in roles.entries) e.key: e.value},
            onChanged: (v) => setState(() => _role = v),
          ),
        ],
      ),
      child: OfficeErpTable<_Person>(
        rows: rows,
        rowKey: (p) => p.key,
        selectedKey: _selectedKey,
        minWidth: 680,
        onRowTap: (p) {
          setState(() => _selectedKey = p.key);
          if (!OfficeErp.wide(context)) OfficeErp.showDetail(context, (_) => _panel(p, onClose: null));
        },
        empty: AppEmptyState(icon: GIcons.users, title: people.isEmpty ? 'Nobody is signed in on a desk yet' : 'Nobody matches the filter', compact: true),
        columns: [
          OfficeErpColumn(
            label: 'Person',
            flex: 4,
            sortValue: (p) => p.name.toLowerCase(),
            cell: (p) => OfficeErpCell.primary(context, p.name, sub: p.role.toUpperCase(), leading: _avatar(context, p.name)),
          ),
          OfficeErpColumn(label: 'Desks', width: 70, numeric: true, sortValue: (p) => p.desks.length, cell: (p) => OfficeErpCell.mono(context, '${p.desks.length}')),
          OfficeErpColumn(label: 'IP address', flex: 3, hideBelow: 760, cell: (p) => OfficeErpCell.mono(context, p.desks.map((d) => d.ipAddress).toSet().join(', '))),
          OfficeErpColumn(label: 'Last seen', width: 110, sortValue: (p) => p.lastActive, cell: (p) => OfficeErpCell.text(context, _ago(p.lastActive), muted: true)),
          OfficeErpColumn(
            label: 'Status',
            width: 90,
            sortValue: (p) => _presenceOf(p.lastActive).index,
            cell: (p) {
              final s = _presenceOf(p.lastActive);
              return OfficeErpChip(_presenceLabel(s), color: _presenceColor(context, s));
            },
          ),
        ],
      ),
    );

    return OfficeErpPage(
      title: 'Users & sessions',
      subtitle: 'Who is signed in on the desks in ${widget.branchDisplay}',
      icon: GIcons.users,
      breadcrumbs: const ['Server', 'Workspace'],
      stats: OfficeErpStatStrip([
        OfficeErpStat(label: 'People signed in', value: '${people.length}', icon: GIcons.users),
        OfficeErpStat(label: 'Active now', value: '$onlineNow', color: c.success, icon: GIcons.checkCircle),
        OfficeErpStat(label: 'Desks in use', value: '${widget.devices.length}', icon: GIcons.desktop),
        OfficeErpStat(label: 'On more than one desk', value: '$multiDesk', color: multiDesk > 0 ? c.info : null, icon: GIcons.swapDesk),
      ]),
      child: OfficeErpMasterDetail(
        master: table,
        detail: selected == null ? null : _panel(selected, onClose: () => setState(() => _selectedKey = null)),
      ),
    );
  }

  Widget _panel(_Person p, {required VoidCallback? onClose}) {
    final s = _presenceOf(p.lastActive);
    return OfficeErpDetailPanel(
      title: p.name,
      subtitle: p.role.toUpperCase(),
      leading: _avatar(context, p.name, radius: 20),
      chips: [
        OfficeErpChip(_presenceLabel(s), color: _presenceColor(context, s)),
        OfficeErpChip('${p.desks.length} desk${p.desks.length == 1 ? '' : 's'}', icon: GIcons.desktop),
      ],
      onClose: onClose,
      children: [
        for (final (i, d) in p.desks.indexed)
          OfficeErpFacts(title: 'Desk ${i + 1}', facts: [
            ('IP address', d.ipAddress),
            ('System', d.osName),
            ('App version', d.appVersion),
            ('Last seen', _ago(d.lastActive)),
            ('Messages', '${d.messagesCount}'),
          ]),
      ],
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Resource monitoring
// ─────────────────────────────────────────────────────────────────────────────

class ServerResourcesView extends StatelessWidget {
  const ServerResourcesView({
    super.key,
    required this.cpuPercent,
    required this.cpuKnown,
    required this.cpuStatus,
    required this.ramPercent,
    required this.ramKnown,
    required this.usedRamGb,
    required this.totalRamGb,
    required this.appProcessRamMb,
    required this.diskPercent,
    required this.diskKnown,
    required this.usedDiskGb,
    required this.totalDiskGb,
    required this.diskDrive,
    required this.lanThroughput,
  });

  final double cpuPercent;
  final bool cpuKnown;
  final String cpuStatus;
  final double ramPercent;
  final bool ramKnown;
  final double usedRamGb;
  final double totalRamGb;
  final double appProcessRamMb;
  final double diskPercent;
  final bool diskKnown;
  final double usedDiskGb;
  final double totalDiskGb;
  final String diskDrive;
  final String lanThroughput;

  String _pct(double v) => '${(v * 100).toStringAsFixed(0)}%';

  Color _load(BuildContext context, double v) {
    final c = context.comfort;
    if (v >= 0.9) return c.danger;
    if (v >= 0.75) return c.warning;
    return c.success;
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final drive = diskDrive.isNotEmpty ? diskDrive : 'C:';
    Widget meter(String label, IconData icon, bool known, double v, String detail) {
      final tone = known ? _load(context, v) : c.textMuted;
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: Gsp.sp4, vertical: Gsp.sp3),
        child: Row(children: [
          Icon(icon, size: 18, color: c.textSecondary),
          const SizedBox(width: Gsp.sp3),
          SizedBox(width: 120, child: Text(label, style: GText.body2Bold(c.textPrimary))),
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(3),
              child: LinearProgressIndicator(value: known ? v.clamp(0.0, 1.0) : null, minHeight: 6, color: tone, backgroundColor: c.surfaceSunken),
            ),
          ),
          const SizedBox(width: Gsp.sp3),
          SizedBox(width: 56, child: Text(known ? _pct(v) : '…', textAlign: TextAlign.end, style: GText.body2Bold(tone))),
          const SizedBox(width: Gsp.sp3),
          SizedBox(width: 200, child: Text(detail, maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.caption(c.textMuted))),
        ]),
      );
    }

    return OfficeErpPage(
      title: 'Resource monitoring',
      subtitle: 'Processor, memory and disk of this server PC',
      icon: GIcons.cpu,
      breadcrumbs: const ['Server', 'Observability'],
      scroll: true,
      stats: OfficeErpStatStrip([
        OfficeErpStat(label: 'Processor', value: cpuKnown ? _pct(cpuPercent) : '…', caption: cpuStatus, color: cpuKnown ? _load(context, cpuPercent) : null, icon: GIcons.cpu),
        OfficeErpStat(
          label: 'Memory',
          value: ramKnown ? '${usedRamGb.toStringAsFixed(1)} GB' : '${appProcessRamMb.toStringAsFixed(0)} MB',
          caption: ramKnown ? 'of ${totalRamGb.toStringAsFixed(1)} GB' : 'GMWF app',
          color: ramKnown ? _load(context, ramPercent) : null,
          icon: GIcons.ram,
        ),
        OfficeErpStat(
          label: 'Disk $drive',
          value: diskKnown ? '${usedDiskGb.toStringAsFixed(0)} GB' : '…',
          caption: diskKnown ? 'of ${totalDiskGb.toStringAsFixed(0)} GB' : null,
          color: diskKnown ? _load(context, diskPercent) : null,
          icon: GIcons.disk,
        ),
        OfficeErpStat(label: 'LAN traffic', value: lanThroughput.isEmpty ? '—' : lanThroughput, icon: GIcons.network),
      ]),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        OfficeErpCard(
          title: 'Usage',
          subtitle: 'Green is fine, amber is busy (75 %+), red is nearly full (90 %+)',
          expand: false,
          child: Column(children: [
            meter('Processor', GIcons.cpu, cpuKnown, cpuPercent, '$cpuStatus load'),
            Divider(height: 1, color: c.border),
            meter('Memory', GIcons.ram, ramKnown, ramPercent,
                ramKnown ? '${usedRamGb.toStringAsFixed(1)} of ${totalRamGb.toStringAsFixed(1)} GB' : 'Measuring…'),
            Divider(height: 1, color: c.border),
            meter('Disk $drive', GIcons.disk, diskKnown, diskPercent,
                diskKnown ? '${usedDiskGb.toStringAsFixed(0)} of ${totalDiskGb.toStringAsFixed(0)} GB' : 'Measuring…'),
          ]),
        ),
        const SizedBox(height: Gsp.sp3),
        OfficeErpFacts(title: 'Details', facts: [
          ('Processor', cpuKnown ? 'Measured live · $cpuStatus' : 'Measuring…'),
          ('Total memory', ramKnown ? '${totalRamGb.toStringAsFixed(1)} GB' : 'Measuring…'),
          ('GMWF app memory', '${appProcessRamMb.toStringAsFixed(0)} MB'),
          ('Main drive', drive),
          ('Drive size', diskKnown ? '${totalDiskGb.toStringAsFixed(0)} GB' : 'Measuring…'),
        ]),
      ]),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// System logs
// ─────────────────────────────────────────────────────────────────────────────

class _LogRow {
  _LogRow(this.n, this.log);
  final int n;
  final NexusParsedLog log;
}

class ServerLogsView extends StatefulWidget {
  const ServerLogsView({super.key, required this.rawLogs, this.onClearLogs});
  final List<String> rawLogs;
  final VoidCallback? onClearLogs;

  @override
  State<ServerLogsView> createState() => _ServerLogsViewState();
}

class _ServerLogsViewState extends State<ServerLogsView> {
  final _search = TextEditingController();
  String _query = '';
  NexusLogSeverity? _type;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  static String _typeLabel(NexusLogSeverity s) => switch (s) {
        NexusLogSeverity.info => 'Info',
        NexusLogSeverity.system => 'System',
        NexusLogSeverity.warn => 'Warning',
        NexusLogSeverity.error => 'Error',
      };

  Color _typeColor(NexusLogSeverity s) {
    final c = context.comfort;
    return switch (s) {
      NexusLogSeverity.info => c.info,
      NexusLogSeverity.system => c.success,
      NexusLogSeverity.warn => c.warning,
      NexusLogSeverity.error => c.danger,
    };
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final raw = widget.rawLogs.reversed.toList();
    final all = [for (final (i, r) in raw.indexed) _LogRow(raw.length - i, NexusParsedLog.fromRawString(r, i))];
    int count(NexusLogSeverity s) => all.where((r) => r.log.severity == s).length;
    final warns = count(NexusLogSeverity.warn), errors = count(NexusLogSeverity.error);

    final q = _query.toLowerCase();
    final rows = all.where((r) {
      if (_type != null && r.log.severity != _type) return false;
      return q.isEmpty || r.log.detail.toLowerCase().contains(q) || r.log.title.toLowerCase().contains(q);
    }).toList();

    return OfficeErpPage(
      title: 'System logs',
      subtitle: 'Events of this server since it started',
      icon: GIcons.history,
      breadcrumbs: const ['Server', 'Observability'],
      actions: [
        OutlinedButton.icon(
          onPressed: all.isEmpty ? null : () => _copy(context, widget.rawLogs.join('\n'), 'All logs'),
          icon: const Icon(GIcons.copy, size: 16),
          label: const Text('Copy all'),
        ),
        if (widget.onClearLogs != null)
          OutlinedButton.icon(
            onPressed: all.isEmpty ? null : widget.onClearLogs,
            icon: const Icon(GIcons.close, size: 16),
            label: const Text('Clear screen'),
          ),
      ],
      stats: OfficeErpStatStrip([
        OfficeErpStat(label: 'Events', value: '${all.length}', icon: GIcons.history, onTap: () => setState(() => _type = null)),
        OfficeErpStat(label: 'System', value: '${count(NexusLogSeverity.system)}', color: c.success, icon: GIcons.checkCircle, onTap: () => setState(() => _type = NexusLogSeverity.system)),
        OfficeErpStat(label: 'Warnings', value: '$warns', color: warns > 0 ? c.warning : null, icon: GIcons.warning, onTap: () => setState(() => _type = NexusLogSeverity.warn)),
        OfficeErpStat(label: 'Errors', value: '$errors', color: errors > 0 ? c.danger : null, icon: GIcons.error, onTap: () => setState(() => _type = NexusLogSeverity.error)),
      ]),
      child: OfficeErpCard(
        toolbar: OfficeErpToolbar(
          search: _search,
          searchHint: 'Search the log',
          onSearch: (v) => setState(() => _query = v),
          filters: [
            // String keys: the kit's dropdown ignores a null choice.
            OfficeErpFilter<String>(
              label: 'Type',
              value: _type?.name ?? 'all',
              options: {'all': 'All', for (final s in NexusLogSeverity.values) s.name: _typeLabel(s)},
              onChanged: (v) => setState(() => _type = NexusLogSeverity.values.where((s) => s.name == v).firstOrNull),
            ),
          ],
        ),
        child: OfficeErpTable<_LogRow>(
          rows: rows,
          rowKey: (r) => '${r.n}',
          pageSizes: const [50, 100, 200],
          minWidth: 560,
          empty: AppEmptyState(icon: GIcons.history, title: all.isEmpty ? 'No events yet' : 'No event matches the filter', compact: true),
          onRowTap: (r) => _copy(context, r.log.raw, 'Log line'),
          columns: [
            OfficeErpColumn(label: 'Time', width: 80, sortValue: (r) => r.n, cell: (r) => OfficeErpCell.mono(context, r.log.timestamp, color: c.textSecondary)),
            OfficeErpColumn(
              label: 'Type',
              width: 90,
              sortValue: (r) => r.log.severity.index,
              cell: (r) => OfficeErpChip(_typeLabel(r.log.severity), color: _typeColor(r.log.severity)),
            ),
            OfficeErpColumn(label: 'Event', flex: 8, cell: (r) => OfficeErpCell.text(context, r.log.detail)),
          ],
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Network & interfaces
// ─────────────────────────────────────────────────────────────────────────────

class _Service {
  const _Service(this.name, this.address, this.protocol, this.note, this.ok, {this.action});
  final String name;
  final String address;
  final String protocol;
  final String note;
  final bool ok;
  final Widget? action;
}

class ServerNetworkView extends StatelessWidget {
  const ServerNetworkView({
    super.key,
    required this.serverIp,
    required this.port,
    required this.lanThroughput,
    required this.connectedClientsCount,
    required this.otherServers,
    required this.firewallMissing,
    required this.onFixFirewall,
  });

  final String serverIp;
  final int port;
  final String lanThroughput;
  final int connectedClientsCount;
  final List<String> otherServers;
  final bool firewallMissing;
  final VoidCallback onFixFirewall;

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final services = <_Service>[
      _Service('Desk link (LAN server)', '$serverIp:$port', 'TCP · WebSocket', 'Serving $connectedClientsCount desks', true),
      _Service('Server beacon', '255.255.255.255:53280', 'UDP broadcast', 'Tells desks where this server is, every 5 s', true),
      _Service('Fingerprint readers', 'device IP:4370', 'TCP · read by PC', 'The branch reader PC reads each device on port 4370', true),
      _Service(
        'Windows Firewall',
        'port $port',
        'Inbound rule',
        firewallMissing ? 'Blocked: other PCs cannot connect' : 'Allowed',
        !firewallMissing,
        action: firewallMissing
            ? FilledButton.icon(onPressed: onFixFirewall, icon: const Icon(GIcons.shield, size: 16), label: const Text('Fix'))
            : null,
      ),
      for (final s in otherServers) _Service('Other GMWF server', s, 'TCP · WebSocket', 'Desks may split between two servers', false),
    ];

    return OfficeErpPage(
      title: 'Network & interfaces',
      subtitle: 'Addresses and ports this server uses on the local network',
      icon: GIcons.network,
      breadcrumbs: const ['Server', 'Observability'],
      stats: OfficeErpStatStrip([
        OfficeErpStat(label: 'Server address', value: serverIp, caption: 'port $port', icon: GIcons.server, onTap: () => _copy(context, '$serverIp:$port', 'Server address')),
        OfficeErpStat(label: 'Desks connected', value: '$connectedClientsCount', icon: GIcons.desktop),
        OfficeErpStat(label: 'LAN traffic', value: lanThroughput.isEmpty ? '—' : lanThroughput, icon: GIcons.network),
        OfficeErpStat(
          label: 'Firewall',
          value: firewallMissing ? 'Blocked' : 'Allowed',
          color: firewallMissing ? c.danger : c.success,
          icon: GIcons.shield,
          onTap: firewallMissing ? onFixFirewall : null,
        ),
      ]),
      child: OfficeErpCard(
        title: 'Network services',
        child: OfficeErpTable<_Service>(
          rows: services,
          rowKey: (s) => '${s.name}|${s.address}',
          minWidth: 720,
          columns: [
            OfficeErpColumn(label: 'Service', flex: 3, cell: (s) => OfficeErpCell.primary(context, s.name, sub: s.note)),
            OfficeErpColumn(label: 'Address', flex: 2, cell: (s) => OfficeErpCell.mono(context, s.address)),
            OfficeErpColumn(label: 'Protocol', flex: 2, hideBelow: 820, cell: (s) => OfficeErpCell.text(context, s.protocol)),
            OfficeErpColumn(
              label: 'Status',
              width: 120,
              cell: (s) => s.action ?? OfficeErpChip(s.ok ? 'OK' : 'Check', color: s.ok ? c.success : c.warning),
            ),
          ],
        ),
      ),
    );
  }
}
