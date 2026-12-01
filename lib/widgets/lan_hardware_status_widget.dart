// lib/widgets/lan_hardware_status_widget.dart
//
// LAN hardware (fingerprint readers, printers, router) ping status, as an Office
// ERP table. Shown as the "LAN hardware" tab of Server › Connected devices.

import 'package:flutter/material.dart';
import 'package:gmwf_ui/gmwf_ui.dart';
import 'package:intl/intl.dart';

import '../services/lan_hardware_scanner_service.dart';
import 'erp/office_erp.dart';

class LanHardwareStatusWidget extends StatefulWidget {
  const LanHardwareStatusWidget({super.key});

  @override
  State<LanHardwareStatusWidget> createState() => _LanHardwareStatusWidgetState();
}

class _LanHardwareStatusWidgetState extends State<LanHardwareStatusWidget> {
  bool _isRefreshing = false;

  @override
  void initState() {
    super.initState();
    // Only while this panel is on screen; the refresh button still scans on demand.
    LanHardwareScannerService().startMonitoring(intervalSeconds: 60);
  }

  @override
  void dispose() {
    // It kept pinging the devices every 15 s for the rest of the session after the panel closed.
    LanHardwareScannerService().stopMonitoring();
    super.dispose();
  }

  Future<void> _manualRefresh() async {
    setState(() => _isRefreshing = true);
    await LanHardwareScannerService().scanAllDevices();
    if (mounted) setState(() => _isRefreshing = false);
  }

  static IconData _icon(String category) => switch (category.toLowerCase()) {
        'biometric' => GIcons.fingerprint,
        'printer' => GIcons.print,
        'router' => GIcons.network,
        'server' => GIcons.server,
        _ => GIcons.desktop,
      };

  static String _kind(String category) => switch (category.toLowerCase()) {
        'biometric' => 'Fingerprint reader',
        'printer' => 'Printer',
        'router' => 'Router',
        'server' => 'Server',
        _ => category.isEmpty ? 'Device' : category,
      };

  @override
  Widget build(BuildContext context) {
    final service = LanHardwareScannerService();
    final c = context.comfort;
    return StreamBuilder<List<LanHardwareDevice>>(
      stream: service.devicesStream,
      initialData: service.currentDevices,
      builder: (context, snapshot) {
        final devices = snapshot.data ?? const <LanHardwareDevice>[];
        final online = devices.where((d) => d.isOnline).length;
        return OfficeErpCard(
          title: 'LAN hardware',
          subtitle: '$online of ${devices.length} answering · checked every minute while this tab is open',
          actions: [
            OutlinedButton.icon(
              onPressed: _isRefreshing ? null : _manualRefresh,
              icon: _isRefreshing
                  ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(GIcons.refresh, size: 16),
              label: const Text('Check now'),
            ),
          ],
          child: OfficeErpTable<LanHardwareDevice>(
            rows: devices,
            rowKey: (d) => d.id,
            minWidth: 640,
            empty: const AppEmptyState(icon: GIcons.network, title: 'No LAN hardware found yet', compact: true),
            columns: [
              OfficeErpColumn(
                label: 'Device',
                flex: 4,
                sortValue: (d) => d.name.toLowerCase(),
                cell: (d) => OfficeErpCell.primary(context, d.name,
                    sub: _kind(d.category),
                    leading: Container(
                      width: 28,
                      height: 28,
                      decoration: BoxDecoration(color: c.brandSoft, borderRadius: BorderRadius.circular(6)),
                      child: Icon(_icon(d.category), size: 16, color: c.brand),
                    )),
              ),
              OfficeErpColumn(label: 'Address', flex: 3, sortValue: (d) => d.ipAddress, cell: (d) => OfficeErpCell.mono(context, '${d.ipAddress}:${d.port}')),
              OfficeErpColumn(
                label: 'Reply',
                width: 80,
                numeric: true,
                sortValue: (d) => d.isOnline ? d.latencyMs : 1 << 30,
                cell: (d) => OfficeErpCell.mono(context, d.isOnline ? '${d.latencyMs} ms' : '—'),
              ),
              OfficeErpColumn(label: 'Checked', width: 100, hideBelow: 700, cell: (d) => OfficeErpCell.text(context, DateFormat('h:mm:ss a').format(d.lastChecked), muted: true)),
              OfficeErpColumn(
                label: 'Status',
                width: 96,
                sortValue: (d) => d.isOnline ? 0 : 1,
                cell: (d) => OfficeErpChip(d.isOnline ? 'Online' : 'No reply', color: d.isOnline ? c.success : c.danger),
              ),
            ],
          ),
        );
      },
    );
  }
}
