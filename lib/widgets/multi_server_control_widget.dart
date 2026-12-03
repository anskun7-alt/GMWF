// lib/widgets/multi_server_control_widget.dart
//
// Server dashboard › System › Multi-server mesh. Office ERP kit (2026-12-01): branch
// filter, stat strip, servers table and a right-hand panel with Ping / Set as primary.

import 'package:gmwf/design/components/app_toast.dart' as toast; // the app's notifications
import 'package:flutter/material.dart';
import 'package:gmwf_ui/gmwf_ui.dart';
import 'package:intl/intl.dart';

import '../realtime/lan_discovery.dart';
import '../services/finance_local_storage.dart';
import '../services/local_storage_service.dart';
import '../services/multi_server_service.dart';
import 'erp/office_erp.dart';

class MultiServerControlWidget extends StatefulWidget {
  final String branchId;
  final VoidCallback? onTriggerSync;

  const MultiServerControlWidget({super.key, required this.branchId, this.onTriggerSync});

  @override
  State<MultiServerControlWidget> createState() => _MultiServerControlWidgetState();
}

class _MultiServerControlWidgetState extends State<MultiServerControlWidget> {
  final Map<String, bool?> _pingResults = {};
  String? _pinging;
  String _selectedBranch = 'all';
  String? _selectedId;
  late Stream<List<ServerNodeInfo>> _stream;

  @override
  void initState() {
    super.initState();
    _selectedBranch = widget.branchId.isEmpty ? 'all' : widget.branchId;
    _stream = MultiServerService().getBranchServersStream(_selectedBranch);
  }

  @override
  void didUpdateWidget(covariant MultiServerControlWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.branchId != widget.branchId && widget.branchId.isNotEmpty) _setBranch(widget.branchId);
  }

  // The stream is made once per branch (it was re-made on every rebuild).
  void _setBranch(String b) => setState(() {
        _selectedBranch = b;
        _selectedId = null;
        _stream = MultiServerService().getBranchServersStream(b);
      });

  void _toast(String msg, {bool error = false}) {
    toast.AppToast.fromSnackBar(SnackBar(
      content: Text(msg),
      backgroundColor: error ? context.comfort.danger : null,
      duration: const Duration(seconds: 3),
    ));
  }

  Future<void> _pingServer(ServerNodeInfo s) async {
    setState(() => _pinging = s.serverId);
    final ok = await LanDiscovery.isReachable(s.ipAddress, s.port);
    if (!mounted) return;
    setState(() {
      _pingResults[s.serverId] = ok;
      _pinging = null;
    });
    _toast(ok ? '${s.ipAddress}:${s.port} answers on the LAN.' : '${s.ipAddress}:${s.port} does not answer on the LAN.', error: !ok);
  }

  Future<void> _promoteServer(ServerNodeInfo server) async {
    final targetBranch = server.branchId.isNotEmpty ? server.branchId : _selectedBranch;
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Make this the main server?'),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Text(
            'Desks of ${LocalStorageService.getBranchName(targetBranch)} will connect to "${server.serverName}" (${server.ipAddress}).',
            style: GText.body2(ctx.comfort.textSecondary),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Make main server')),
        ],
      ),
    );
    if (confirm != true) return;
    await MultiServerService().promoteToPrimary(targetBranch, server.serverId, server.ipAddress);
    if (mounted) _toast('${server.serverName} is now the main server.');
  }

  @override
  Widget build(BuildContext context) {
    final branches = <String, String>{
      'all': 'All branches',
      for (final b in FinanceLocalStorage.getAllBranches([]))
        if ((b['id']?.toString() ?? '') != 'all') b['id'].toString(): (b['name'] ?? b['id']).toString(),
    };

    return StreamBuilder<List<ServerNodeInfo>>(
      stream: _stream,
      builder: (context, snapshot) {
        final c = context.comfort;
        final servers = snapshot.data ?? const <ServerNodeInfo>[];
        final online = servers.where((s) => s.isOnline).length;
        final primary = servers.where((s) => s.role == 'primary').length;
        final queued = servers.fold<int>(0, (n, s) => n + s.syncQueueSize);
        final selected = servers.where((s) => s.serverId == _selectedId).firstOrNull;

        final table = OfficeErpCard(
          toolbar: OfficeErpToolbar(
            filters: [
              OfficeErpFilter<String>(label: 'Branch', value: _selectedBranch, width: 200, options: branches, onChanged: _setBranch),
            ],
            trailing: [
              if (widget.onTriggerSync != null)
                OutlinedButton.icon(onPressed: widget.onTriggerSync, icon: const Icon(GIcons.sync, size: 16), label: const Text('Sync to cloud now')),
            ],
          ),
          child: snapshot.connectionState == ConnectionState.waiting && servers.isEmpty
              ? const Center(child: CircularProgressIndicator())
              : OfficeErpTable<ServerNodeInfo>(
                  rows: servers,
                  rowKey: (s) => s.serverId,
                  selectedKey: _selectedId,
                  minWidth: 760,
                  onRowTap: (s) {
                    setState(() => _selectedId = s.serverId);
                    if (!OfficeErp.wide(context)) OfficeErp.showDetail(context, (_) => _panel(s, onClose: null));
                  },
                  empty: const AppEmptyState(
                    icon: GIcons.server,
                    title: 'No server registered here yet',
                    subtitle: 'A server PC registers itself when GMWF starts on it.',
                    compact: true,
                  ),
                  columns: [
                    OfficeErpColumn(
                      label: 'Server',
                      flex: 4,
                      sortValue: (s) => s.serverName.toLowerCase(),
                      cell: (s) => OfficeErpCell.primary(context, s.serverName, sub: LocalStorageService.getBranchName(s.branchId)),
                    ),
                    OfficeErpColumn(label: 'Address', flex: 3, sortValue: (s) => s.ipAddress, cell: (s) => OfficeErpCell.mono(context, '${s.ipAddress}:${s.port}')),
                    OfficeErpColumn(
                      label: 'Role',
                      width: 96,
                      sortValue: (s) => s.role == 'primary' ? 0 : 1,
                      cell: (s) => OfficeErpChip(s.role == 'primary' ? 'Main' : 'Backup', color: s.role == 'primary' ? c.brand : c.textSecondary),
                    ),
                    OfficeErpColumn(label: 'Desks', width: 70, numeric: true, sortValue: (s) => s.connectedClients, cell: (s) => OfficeErpCell.mono(context, '${s.connectedClients}')),
                    OfficeErpColumn(label: 'To upload', width: 90, numeric: true, sortValue: (s) => s.syncQueueSize, cell: (s) => OfficeErpCell.mono(context, '${s.syncQueueSize}', color: s.syncQueueSize > 0 ? c.warning : null)),
                    OfficeErpColumn(label: 'Last heartbeat', width: 120, hideBelow: 860, sortValue: (s) => s.lastHeartbeat, cell: (s) => OfficeErpCell.text(context, DateFormat('h:mm:ss a').format(s.lastHeartbeat), muted: true)),
                    OfficeErpColumn(
                      label: 'Status',
                      width: 90,
                      sortValue: (s) => s.isOnline ? 0 : 1,
                      cell: (s) => OfficeErpChip(s.isOnline ? 'Online' : 'Offline', color: s.isOnline ? c.success : c.textMuted),
                    ),
                  ],
                ),
        );

        return OfficeErpPage(
          title: 'Multi-server mesh',
          subtitle: 'Server PCs of each branch and which one is the main server',
          icon: GIcons.server,
          breadcrumbs: const ['Server', 'System'],
          stats: OfficeErpStatStrip([
            OfficeErpStat(label: 'Servers', value: '${servers.length}', icon: GIcons.server),
            OfficeErpStat(label: 'Online', value: '$online', color: c.success, icon: GIcons.checkCircle),
            OfficeErpStat(label: 'Main servers', value: '$primary', icon: GIcons.star),
            OfficeErpStat(label: 'Waiting to upload', value: '$queued', color: queued > 0 ? c.warning : null, icon: GIcons.upload),
          ]),
          child: OfficeErpMasterDetail(
            master: table,
            detail: selected == null ? null : _panel(selected, onClose: () => setState(() => _selectedId = null)),
          ),
        );
      },
    );
  }

  Widget _panel(ServerNodeInfo s, {required VoidCallback? onClose}) {
    final c = context.comfort;
    final ping = _pingResults[s.serverId];
    final isPrimary = s.role == 'primary';
    return OfficeErpDetailPanel(
      title: s.serverName,
      subtitle: '${s.ipAddress}:${s.port}',
      leading: GModuleTile(icon: GIcons.server, size: 40),
      chips: [
        OfficeErpChip(s.isOnline ? 'Online' : 'Offline', color: s.isOnline ? c.success : c.textMuted),
        OfficeErpChip(isPrimary ? 'Main server' : 'Backup', color: isPrimary ? c.brand : null),
        if (ping != null) OfficeErpChip(ping ? 'Answers on LAN' : 'No LAN reply', color: ping ? c.success : c.danger),
      ],
      onClose: onClose,
      actions: [
        OutlinedButton.icon(
          onPressed: _pinging != null ? null : () => _pingServer(s),
          icon: _pinging == s.serverId
              ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2))
              : const Icon(GIcons.network, size: 16),
          label: const Text('Ping on LAN'),
        ),
        if (!isPrimary)
          FilledButton.icon(onPressed: () => _promoteServer(s), icon: const Icon(GIcons.star, size: 16), label: const Text('Make main server')),
      ],
      children: [
        OfficeErpFacts(title: 'Server', facts: [
          ('Branch', LocalStorageService.getBranchName(s.branchId)),
          ('Address', '${s.ipAddress}:${s.port}'),
          ('App version', s.appVersion),
          ('Server id', s.serverId),
        ]),
        OfficeErpFacts(title: 'Now', facts: [
          ('Desks connected', '${s.connectedClients}'),
          ('Waiting to upload', '${s.syncQueueSize}'),
          ('Last heartbeat', DateFormat('d MMM, h:mm:ss a').format(s.lastHeartbeat)),
        ]),
      ],
    );
  }
}
