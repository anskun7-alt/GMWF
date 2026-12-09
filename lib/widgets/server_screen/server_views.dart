// lib/widgets/server_screen/server_views.dart
//
// Server screen pages on the Office ERP kit (redesign 2026-12-09). Colours come from
// gmwf_ui (the signed-in user's own theme); the top bar of the server screen shows
// the page title, so these pages draw only their stat strip, toolbar and table.
//
//   ServerDesksView      Desks & staff › Desks
//   ServerStaffView      Desks & staff › Staff (one row per person)
//   ServerActivityLog    Activity log
//   ServerNetworkView    Network › This server

import 'package:gmwf/design/components/app_toast.dart' as toast; // the app's notifications
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:gmwf_ui/gmwf_ui.dart';
import 'package:intl/intl.dart';

import '../erp/office_erp.dart';
import '../gmwf_empty_state.dart';
import 'server_models.dart';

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

/// "Just now", "5 min ago" … for a time on this PC.
String serverAgo(DateTime t) {
  final d = DateTime.now().difference(t);
  if (d.inSeconds < 15) return 'Just now';
  if (d.inSeconds < 60) return '${d.inSeconds} s ago';
  if (d.inMinutes < 60) return '${d.inMinutes} min ago';
  if (d.inHours < 24) return '${d.inHours} h ago';
  return DateFormat('dd-MM-yyyy, hh:mm a').format(t);
}

/// Online / Idle / Offline chip of a desk.
Widget serverPresenceChip(BuildContext context, DateTime lastActive) {
  final p = _presenceOf(lastActive);
  return OfficeErpChip(_presenceLabel(p), color: _presenceColor(context, p));
}

/// Round initial of a person / desk.
Widget serverAvatar(BuildContext context, String name, {double radius = 14}) {
  final c = context.comfort;
  return CircleAvatar(
    radius: radius,
    backgroundColor: c.brandSoft,
    child: Text(name.isEmpty ? '?' : name[0].toUpperCase(), style: GText.label(c.brand)),
  );
}

void serverCopy(String text, String what) {
  Clipboard.setData(ClipboardData(text: text));
  toast.AppToast.fromSnackBar(SnackBar(content: Text('$what copied'), duration: const Duration(seconds: 2)));
}

String serverLogTypeLabel(ServerLogType s) => switch (s) {
      ServerLogType.info => 'Info',
      ServerLogType.system => 'Done',
      ServerLogType.warn => 'Warning',
      ServerLogType.error => 'Error',
    };

Color serverLogTypeColor(BuildContext context, ServerLogType s) {
  final c = context.comfort;
  return switch (s) {
    ServerLogType.info => c.info,
    ServerLogType.system => c.success,
    ServerLogType.warn => c.warning,
    ServerLogType.error => c.danger,
  };
}

// ─────────────────────────────────────────────────────────────────────────────
// Desks
// ─────────────────────────────────────────────────────────────────────────────

class ServerDesksView extends StatefulWidget {
  const ServerDesksView({super.key, required this.devices});
  final List<ServerDeskItem> devices;

  @override
  State<ServerDesksView> createState() => _ServerDesksViewState();
}

class _ServerDesksViewState extends State<ServerDesksView> {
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

    final table = OfficeErpCard(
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
      child: OfficeErpTable<ServerDeskItem>(
        rows: rows,
        rowKey: (d) => d.id,
        selectedKey: _selectedId,
        minWidth: 760,
        onRowTap: (d) {
          setState(() => _selectedId = d.id);
          if (!OfficeErp.wide(context)) OfficeErp.showDetail(context, (_) => _panel(d, onClose: null));
        },
        empty: all.isEmpty
            ? const GmwfEmptyState(
                illustration: GEmptyIllustrationKind.people,
                title: 'No desk is connected yet',
                message: 'Desks on this network connect here by themselves when GMWF starts on them.',
                compact: true,
              )
            : const GmwfEmptyState.search(compact: true),
        columns: [
          OfficeErpColumn(
            label: 'Desk',
            flex: 4,
            sortValue: (d) => d.name.toLowerCase(),
            cell: (d) => OfficeErpCell.primary(context, d.name, sub: d.role.toUpperCase(), leading: serverAvatar(context, d.name)),
          ),
          OfficeErpColumn(label: 'IP address', flex: 2, sortValue: (d) => d.ipAddress, cell: (d) => OfficeErpCell.mono(context, d.ipAddress)),
          OfficeErpColumn(label: 'System', flex: 2, hideBelow: 900, cell: (d) => OfficeErpCell.text(context, d.osName)),
          OfficeErpColumn(label: 'App', width: 80, hideBelow: 820, sortValue: (d) => d.appVersion, cell: (d) => OfficeErpCell.mono(context, d.appVersion)),
          OfficeErpColumn(label: 'Messages', width: 90, numeric: true, sortValue: (d) => d.messagesCount, cell: (d) => OfficeErpCell.mono(context, '${d.messagesCount}')),
          OfficeErpColumn(label: 'Last seen', width: 110, sortValue: (d) => d.lastActive, cell: (d) => OfficeErpCell.text(context, serverAgo(d.lastActive), muted: true)),
          OfficeErpColumn(label: 'Status', width: 90, sortValue: (d) => _presenceOf(d.lastActive).index, cell: (d) => serverPresenceChip(context, d.lastActive)),
        ],
      ),
    );

    return OfficeErpPage(
      title: 'Desks',
      subtitle: 'Desks linked to this server',
      icon: GIcons.desktop,
      stats: OfficeErpStatStrip([
        OfficeErpStat(label: 'Desks', value: '${all.length}', icon: GIcons.desktop, onTap: () => setState(() => _status = 'all')),
        OfficeErpStat(label: 'Online', value: '$online', color: c.success, icon: GIcons.checkCircle, onTap: () => setState(() => _status = 'online')),
        OfficeErpStat(label: 'Idle', value: '$idle', color: idle > 0 ? c.warning : null, icon: GIcons.time, onTap: () => setState(() => _status = 'idle')),
        OfficeErpStat(label: 'Offline', value: '$offline', color: offline > 0 ? c.danger : null, icon: GIcons.cloudOff, onTap: () => setState(() => _status = 'offline')),
      ]),
      child: OfficeErpMasterDetail(
        master: table,
        detail: selected == null ? null : _panel(selected, onClose: () => setState(() => _selectedId = null)),
      ),
    );
  }

  Widget _panel(ServerDeskItem d, {required VoidCallback? onClose}) {
    return OfficeErpDetailPanel(
      title: d.name,
      subtitle: d.role.toUpperCase(),
      leading: serverAvatar(context, d.name, radius: 20),
      chips: [serverPresenceChip(context, d.lastActive)],
      onClose: onClose,
      actions: [
        OutlinedButton.icon(
          onPressed: () => serverCopy(d.ipAddress, 'IP address'),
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
          ('Last seen', serverAgo(d.lastActive)),
          ('Messages', '${d.messagesCount}'),
          ('Link id', d.id),
        ]),
      ],
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Staff (one row per person; the desks they use are in the panel)
// ─────────────────────────────────────────────────────────────────────────────

class _Person {
  _Person(this.name, this.role);
  final String name;
  final String role;
  final List<ServerDeskItem> desks = [];
  String get key => '${name.toLowerCase()}|${role.toLowerCase()}';
  DateTime get lastActive => desks.map((d) => d.lastActive).reduce((a, b) => a.isAfter(b) ? a : b);
}

class ServerStaffView extends StatefulWidget {
  const ServerStaffView({super.key, required this.devices, required this.branchDisplay});
  final List<ServerDeskItem> devices;
  final String branchDisplay;

  @override
  State<ServerStaffView> createState() => _ServerStaffViewState();
}

class _ServerStaffViewState extends State<ServerStaffView> {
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
        empty: people.isEmpty
            ? const GmwfEmptyState(
                illustration: GEmptyIllustrationKind.people,
                title: 'Nobody is signed in on a desk yet',
                compact: true,
              )
            : const GmwfEmptyState.search(compact: true),
        columns: [
          OfficeErpColumn(
            label: 'Person',
            flex: 4,
            sortValue: (p) => p.name.toLowerCase(),
            cell: (p) => OfficeErpCell.primary(context, p.name, sub: p.role.toUpperCase(), leading: serverAvatar(context, p.name)),
          ),
          OfficeErpColumn(label: 'Desks', width: 70, numeric: true, sortValue: (p) => p.desks.length, cell: (p) => OfficeErpCell.mono(context, '${p.desks.length}')),
          OfficeErpColumn(label: 'IP address', flex: 3, hideBelow: 760, cell: (p) => OfficeErpCell.mono(context, p.desks.map((d) => d.ipAddress).toSet().join(', '))),
          OfficeErpColumn(label: 'Last seen', width: 110, sortValue: (p) => p.lastActive, cell: (p) => OfficeErpCell.text(context, serverAgo(p.lastActive), muted: true)),
          OfficeErpColumn(label: 'Status', width: 90, sortValue: (p) => _presenceOf(p.lastActive).index, cell: (p) => serverPresenceChip(context, p.lastActive)),
        ],
      ),
    );

    return OfficeErpPage(
      title: 'Staff',
      subtitle: 'Who is signed in on the desks in ${widget.branchDisplay}',
      icon: GIcons.users,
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
    return OfficeErpDetailPanel(
      title: p.name,
      subtitle: p.role.toUpperCase(),
      leading: serverAvatar(context, p.name, radius: 20),
      chips: [
        serverPresenceChip(context, p.lastActive),
        OfficeErpChip('${p.desks.length} desk${p.desks.length == 1 ? '' : 's'}', icon: GIcons.desktop),
      ],
      onClose: onClose,
      children: [
        for (final (i, d) in p.desks.indexed)
          OfficeErpFacts(title: 'Desk ${i + 1}', facts: [
            ('IP address', d.ipAddress),
            ('System', d.osName),
            ('App version', d.appVersion),
            ('Last seen', serverAgo(d.lastActive)),
            ('Messages', '${d.messagesCount}'),
          ]),
      ],
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Activity log
// ─────────────────────────────────────────────────────────────────────────────

class _LogRow {
  _LogRow(this.n, this.log);
  final int n;
  final ServerLogLine log;
}

class ServerActivityLog extends StatefulWidget {
  const ServerActivityLog({super.key, required this.rawLogs, this.onClearLogs});
  final List<String> rawLogs;
  final VoidCallback? onClearLogs;

  @override
  State<ServerActivityLog> createState() => _ServerActivityLogState();
}

class _ServerActivityLogState extends State<ServerActivityLog> {
  final _search = TextEditingController();
  String _query = '';
  ServerLogType? _type;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final raw = widget.rawLogs.toList(); // newest first, as the server keeps it
    final all = [for (final (i, r) in raw.indexed) _LogRow(raw.length - i, ServerLogLine.parse(r))];
    int count(ServerLogType s) => all.where((r) => r.log.type == s).length;
    final warns = count(ServerLogType.warn), errors = count(ServerLogType.error);

    final q = _query.toLowerCase();
    final rows = all.where((r) {
      if (_type != null && r.log.type != _type) return false;
      return q.isEmpty || r.log.detail.toLowerCase().contains(q);
    }).toList();

    return OfficeErpPage(
      title: 'Activity log',
      subtitle: 'What this server did since it started. Click a line to copy it.',
      icon: GIcons.history,
      actions: [
        OutlinedButton.icon(
          onPressed: all.isEmpty ? null : () => serverCopy(widget.rawLogs.join('\n'), 'The whole log'),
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
        OfficeErpStat(label: 'Done', value: '${count(ServerLogType.system)}', color: c.success, icon: GIcons.checkCircle, onTap: () => setState(() => _type = ServerLogType.system)),
        OfficeErpStat(label: 'Warnings', value: '$warns', color: warns > 0 ? c.warning : null, icon: GIcons.warning, onTap: () => setState(() => _type = ServerLogType.warn)),
        OfficeErpStat(label: 'Errors', value: '$errors', color: errors > 0 ? c.danger : null, icon: GIcons.error, onTap: () => setState(() => _type = ServerLogType.error)),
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
              options: {'all': 'All', for (final s in ServerLogType.values) s.name: serverLogTypeLabel(s)},
              onChanged: (v) => setState(() => _type = ServerLogType.values.where((s) => s.name == v).firstOrNull),
            ),
          ],
        ),
        child: OfficeErpTable<_LogRow>(
          rows: rows,
          rowKey: (r) => '${r.n}',
          pageSizes: const [50, 100, 200],
          minWidth: 560,
          empty: all.isEmpty
              ? const GmwfEmptyState(illustration: GEmptyIllustrationKind.activity, title: 'Nothing logged yet', compact: true)
              : const GmwfEmptyState.search(compact: true),
          onRowTap: (r) => serverCopy(r.log.raw, 'Log line'),
          columns: [
            OfficeErpColumn(label: 'Time', width: 80, sortValue: (r) => r.n, cell: (r) => OfficeErpCell.mono(context, r.log.timestamp, color: c.textSecondary)),
            OfficeErpColumn(
              label: 'Type',
              width: 90,
              sortValue: (r) => r.log.type.index,
              cell: (r) => OfficeErpChip(serverLogTypeLabel(r.log.type), color: serverLogTypeColor(context, r.log.type)),
            ),
            OfficeErpColumn(label: 'Event', flex: 8, cell: (r) => OfficeErpCell.text(context, r.log.detail)),
          ],
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Network › This server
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
      _Service('Attendance devices', 'device IP:4370', 'TCP · read by PC', 'The branch reader PC reads each device on port 4370', true),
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
      title: 'This server',
      subtitle: 'Addresses and ports this server uses on the local network',
      icon: GIcons.network,
      stats: OfficeErpStatStrip([
        OfficeErpStat(label: 'Server address', value: serverIp, caption: 'port $port · click to copy', icon: GIcons.server, onTap: () => serverCopy('$serverIp:$port', 'Server address')),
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
