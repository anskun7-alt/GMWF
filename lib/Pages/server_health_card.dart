// lib/pages/server_health_card.dart
//
// Read-only health figures for the server screen (2026-12-04): last successful upload,
// daily-quota pause and the last UI stall from gmwf_perf.log. Refreshes every 10 s; reads
// only the last 64 KB of the log.
//
// 2026-12-09 (server redesign): no own card any more. [builder] draws the figures where
// the Overview wants them (stat strip + This PC card), so nothing is shown twice: the
// upload count lives in the top bar and the desk count in the stat strip.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../services/quota_service.dart';
import '../services/sync_service.dart';

/// Figures read by [ServerHealthCard].
class ServerHealth {
  const ServerHealth({this.lastUpload, this.pausedUntil, this.lastStall});

  final DateTime? lastUpload;

  /// Set while uploads wait for the cloud's daily limit to reset.
  final DateTime? pausedUntil;

  /// Last screen freeze, e.g. "~700 ms at 12:49"; null when none was logged.
  final String? lastStall;
}

class ServerHealthCard extends StatefulWidget {
  const ServerHealthCard({super.key, required this.builder});

  final Widget Function(BuildContext context, ServerHealth health) builder;

  @visibleForTesting
  static String? lastStallIn(String text) => _ServerHealthCardState.lastStallIn(text);

  @override
  State<ServerHealthCard> createState() => _ServerHealthCardState();
}

class _ServerHealthCardState extends State<ServerHealthCard> {
  Timer? _timer;
  ServerHealth _health = const ServerHealth();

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

  static final _stallRe = RegExp(r'^\[(\d{4}-\d{2}-\d{2})T(\d{2}:\d{2})[^\]]*\]\s*\[UiStall\][^~\d]*~?(\d+)\s*ms');

  /// The last "[UiStall]" line in the tail of [text], as "~700 ms at 12:49".
  static String? lastStallIn(String text) {
    final lines = const LineSplitter().convert(text);
    for (var i = lines.length - 1; i >= 0; i--) {
      final l = lines[i];
      if (!l.contains('[UiStall]')) continue;
      final m = _stallRe.firstMatch(l.trim());
      if (m == null) return 'Logged (see gmwf_perf.log)';
      final today = DateTime.now().toIso8601String().substring(0, 10);
      final day = m.group(1)!;
      final when = day == today ? m.group(2)! : '${day.substring(8, 10)}-${day.substring(5, 7)}-${day.substring(0, 4)} ${m.group(2)}';
      return '~${m.group(3)} ms at $when';
    }
    return null;
  }

  Future<String?> _readLastStall() async {
    if (kIsWeb) return null;
    try {
      final f = File(p.join((await getApplicationSupportDirectory()).path, 'gmwf_perf.log'));
      if (!await f.exists()) return null;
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
      return null;
    }
  }

  Future<void> _refresh() async {
    final stall = await _readLastStall();
    if (!mounted) return;
    setState(() {
      _health = ServerHealth(
        lastUpload: SyncService.lastUploadOkAt,
        pausedUntil: QuotaService.isPausedForDailyReset ? QuotaService.dailyResetPauseUntil?.toLocal() : null,
        lastStall: stall,
      );
    });
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _health);
}
