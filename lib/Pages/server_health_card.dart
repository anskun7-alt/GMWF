// lib/pages/server_health_card.dart
//
// Small read-only health card for the server screen (2026-12-04): upload queue size, last
// successful upload, daily-quota pause, connected desks and the last UI stall from
// gmwf_perf.log. Refreshes every 10 s; reads only the last 64 KB of the log.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:intl/intl.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../services/local_storage_service.dart';
import '../services/quota_service.dart';
import '../services/sync_service.dart';

class ServerHealthCard extends StatefulWidget {
  const ServerHealthCard({super.key, required this.connectedDesks});

  /// Connected desks, read on each refresh.
  final int Function() connectedDesks;

  @visibleForTesting
  static String lastStallIn(String text) => _ServerHealthCardState.lastStallIn(text);

  @override
  State<ServerHealthCard> createState() => _ServerHealthCardState();
}

class _ServerHealthCardState extends State<ServerHealthCard> {
  Timer? _timer;
  int _queue = 0;
  int _desks = 0;
  DateTime? _pausedUntil;
  DateTime? _lastUpload;
  String _lastStall = '—';

  @override
  void initState() {
    super.initState();
    _refresh();
    _timer = Timer.periodic(const Duration(seconds: 10), (_) => _refresh());
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  static int _boxLen(String name) => Hive.isBoxOpen(name) ? Hive.box(name).length : 0;

  /// The last "[UiStall]" line in the tail of [text], shortened.
  @visibleForTesting
  static String lastStallIn(String text) {
    final lines = const LineSplitter().convert(text);
    for (var i = lines.length - 1; i >= 0; i--) {
      final l = lines[i];
      if (l.contains('[UiStall]')) return l.length > 140 ? '${l.substring(0, 140)}…' : l;
    }
    return '—';
  }

  Future<String> _readLastStall() async {
    if (kIsWeb) return '—';
    try {
      final f = File(p.join((await getApplicationSupportDirectory()).path, 'gmwf_perf.log'));
      if (!await f.exists()) return '—';
      final len = await f.length();
      final raf = await f.open();
      try {
        final start = len > 65536 ? len - 65536 : 0;
        await raf.setPosition(start);
        final bytes = await raf.read(len - start);
        return lastStallIn(utf8.decode(bytes, allowMalformed: true));
      } finally {
        await raf.close();
      }
    } catch (_) {
      return '—';
    }
  }

  Future<void> _refresh() async {
    final stall = await _readLastStall();
    if (!mounted) return;
    setState(() {
      _queue = _boxLen(LocalStorageService.syncBox) + _boxLen('server_sync_queue');
      _desks = widget.connectedDesks();
      _pausedUntil = QuotaService.isPausedForDailyReset ? QuotaService.dailyResetPauseUntil : null;
      _lastUpload = SyncService.lastUploadOkAt;
      _lastStall = stall;
    });
  }

  @override
  Widget build(BuildContext context) {
    final fmt = DateFormat('dd MMM HH:mm:ss');
    final t = Theme.of(context).textTheme;
    Widget row(String k, String v) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 2),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            SizedBox(width: 150, child: Text(k, style: t.bodySmall)),
            Expanded(child: Text(v, style: t.bodySmall?.copyWith(fontWeight: FontWeight.w600))),
          ]),
        );
    return Card(
      margin: const EdgeInsets.all(8),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Server health', style: t.titleSmall),
          const SizedBox(height: 6),
          row('Waiting to upload', '$_queue'),
          row('Last upload', _lastUpload == null ? 'none since start' : fmt.format(_lastUpload!)),
          row('Daily limit pause', _pausedUntil == null ? 'no' : 'until ${fmt.format(_pausedUntil!.toLocal())}'),
          row('Connected desks', '$_desks'),
          row('Last screen freeze', _lastStall),
        ]),
      ),
    );
  }
}
