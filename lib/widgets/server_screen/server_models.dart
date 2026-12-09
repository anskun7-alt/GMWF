// lib/widgets/server_screen/server_models.dart
//
// Plain data used by the server screen (2026-12-09 redesign). Moved here from the
// retired nexus_server_dashboard widgets; no UI in this file.

/// One desk linked to this LAN server.
class ServerDeskItem {
  final String id;
  final String name;
  final String role;
  final String ipAddress;
  final String osName;
  final String appVersion;
  final DateTime lastActive;
  final int messagesCount;

  const ServerDeskItem({
    required this.id,
    required this.name,
    required this.role,
    required this.ipAddress,
    required this.osName,
    required this.appVersion,
    required this.lastActive,
    this.messagesCount = 0,
  });
}

/// One processor / memory sample for the Overview chart (0.0 – 1.0).
class ServerTelemetryPoint {
  final DateTime timestamp;
  final double cpuPercent;
  final double ramPercent;

  const ServerTelemetryPoint({required this.timestamp, required this.cpuPercent, required this.ramPercent});
}

enum ServerLogType { info, system, warn, error }

/// One line of the server's activity log, split into time / type / text.
class ServerLogLine {
  final ServerLogType type;
  final String detail;
  final String timestamp;
  final String raw;

  const ServerLogLine({required this.type, required this.detail, required this.timestamp, required this.raw});

  static const _leading = ['✅', '⚠️', '❌', '📨', 'ℹ️', '⏱️', '🚀', '🔄', '🟢'];

  static ServerLogLine parse(String raw) {
    var clean = raw.trim();
    var timestamp = '';
    // "[16:20:15] text" (older lines) or "16:20:15 - text" (the server's _addLog).
    final m = RegExp(r'^\[(\d{1,2}:\d{2}(?::\d{2})?)\]').firstMatch(clean) ??
        RegExp(r'^(\d{1,2}:\d{2}(?::\d{2})?)\s+-\s+').firstMatch(clean);
    if (m != null) {
      timestamp = m.group(1)!;
      clean = clean.substring(m.end).trim();
    }
    final lower = clean.toLowerCase();
    var type = ServerLogType.info;
    if (clean.contains('✅') || lower.contains('synced') || lower.contains('started')) {
      type = ServerLogType.system;
    } else if (clean.contains('⚠') || lower.contains('warning') || lower.contains('duplicate')) {
      type = ServerLogType.warn;
    } else if (clean.contains('❌') || lower.contains('error') || lower.contains('failed')) {
      type = ServerLogType.error;
    }
    var detail = clean;
    for (final p in _leading) {
      if (detail.startsWith(p)) {
        detail = detail.substring(p.length).trim();
        break;
      }
    }
    return ServerLogLine(type: type, detail: detail, timestamp: timestamp, raw: raw);
  }
}
