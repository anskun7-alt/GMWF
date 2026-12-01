// Read-only audit of the upload queues on this PC.
// Copies the Hive files to a temp folder first, so the running app is never touched.
//   dart run tool/audit_sync_backlog.dart [hiveDir]
import 'dart:io';
import 'package:hive/hive.dart';

class _AnyAdapter extends TypeAdapter<dynamic> {
  _AnyAdapter(this.typeId);
  @override
  final int typeId;
  @override
  dynamic read(BinaryReader reader) {
    try {
      final n = reader.readByte();
      final f = <int, dynamic>{};
      for (var i = 0; i < n; i++) {
        f[reader.readByte()] = reader.read();
      }
      return f;
    } catch (_) {
      return {};
    }
  }

  @override
  void write(BinaryWriter writer, dynamic obj) {}
}

class _TsAdapter extends TypeAdapter<dynamic> {
  @override
  final int typeId = 100;
  @override
  dynamic read(BinaryReader reader) {
    try {
      return {'seconds': reader.readInt(), 'nanoseconds': reader.readInt()};
    } catch (_) {
      return {};
    }
  }

  @override
  void write(BinaryWriter writer, dynamic obj) {}
}

const _boxes = [
  'sync_queue',
  'dead_letter_queue',
  'local_sync_meta',
  'realtime_outbox',
  'realtime_outbox_meta',
  'realtime_failed_outbox',
  'sync_failures',
  'server_sync_queue',
];

DateTime? _ts(dynamic v) {
  if (v == null) return null;
  if (v is int) {
    if (v > 100000000000) return DateTime.fromMillisecondsSinceEpoch(v);
    return DateTime.fromMillisecondsSinceEpoch(v * 1000);
  }
  if (v is DateTime) return v;
  if (v is Map && v['seconds'] is int) {
    return DateTime.fromMillisecondsSinceEpoch((v['seconds'] as int) * 1000);
  }
  return DateTime.tryParse(v.toString());
}

String _age(DateTime? t) {
  if (t == null) return 'no-time';
  final d = DateTime.now().difference(t).inDays;
  if (d < 1) return 'today';
  if (d < 2) return '1d';
  if (d < 8) return '2-7d';
  if (d < 31) return '8-30d';
  if (d < 61) return '31-60d';
  return '60d+';
}

String _short(dynamic v, [int max = 160]) {
  final s = v.toString();
  return s.length > max ? '${s.substring(0, max)}…' : s;
}

Future<void> main(List<String> args) async {
  final src = Directory(args.isNotEmpty
      ? args.first
      : '${Platform.environment['APPDATA']}\\com.example\\gmwf\\gmwf_hive');
  final tmp = Directory('${Directory.systemTemp.path}\\gmwf_queue_audit_${DateTime.now().millisecondsSinceEpoch}');
  tmp.createSync(recursive: true);
  for (final b in _boxes) {
    final f = File('${src.path}\\$b.hive');
    if (f.existsSync()) f.copySync('${tmp.path}\\$b.hive');
  }
  Hive.init(tmp.path);
  Hive.registerAdapter(_TsAdapter());
  for (final id in [101, 102, 103, 104, 105, 110, 120, 130, 131, 132, 133, 140, 150]) {
    try {
      Hive.registerAdapter(_AnyAdapter(id));
    } catch (_) {}
  }

  for (final name in _boxes) {
    if (!File('${tmp.path}\\$name.hive').existsSync()) continue;
    Box box;
    try {
      box = await Hive.openBox(name);
    } catch (e) {
      print('== $name: cannot open ($e)');
      continue;
    }
    print('\n================ $name (${box.length} items) ================');
    if (name.contains('meta')) {
      for (final k in box.keys) {
        print('  $k = ${_short(box.get(k), 300)}');
      }
      continue;
    }
    final groups = <String, int>{};
    final samples = <String, List<String>>{};
    final errors = <String, int>{};
    for (final k in box.keys) {
      final v = box.get(k);
      if (v is! Map) {
        groups['<non-map ${v.runtimeType}>'] = (groups['<non-map ${v.runtimeType}>'] ?? 0) + 1;
        continue;
      }
      final type = (v['type'] ?? v['action'] ?? v['op'] ?? v['kind'] ?? '?').toString();
      final data = v['data'] is Map ? v['data'] as Map : v;
      final branch = (v['branchId'] ?? data['branchId'] ?? data['branch'] ?? v['branch'] ?? '-').toString();
      final t = _ts(v['createdAt'] ?? v['queuedAt'] ?? v['timestamp'] ?? v['enqueuedAt'] ?? data['createdAt'] ?? data['date']);
      final retries = (v['retryCount'] ?? v['retries'] ?? v['attempts'] ?? 0).toString();
      final g = '$type | $branch | ${_age(t)} | retry=$retries';
      groups[g] = (groups[g] ?? 0) + 1;
      final err = (v['lastError'] ?? v['error'] ?? v['failReason'] ?? '').toString();
      if (err.isNotEmpty) {
        final e = '$type: ${_short(err, 140)}';
        errors[e] = (errors[e] ?? 0) + 1;
      }
      if (name == 'sync_queue' && box.length <= 60) {
        print('  · $type ${v['entityId'] ?? v['patientId'] ?? ''} status=${v['status']} attempts=${v['attempts']} '
            'created=${v['createdAt']} enq=${v['enqueuedAt']} last=${v['lastAttempt']} healed=${v['healedAt']} '
            'date=${v['dateKey']} err=${_short(v['lastError'] ?? '', 120)}');
      }
      final s = samples.putIfAbsent(type, () => []);
      if (s.length < 2) s.add('key=$k keys=${v.keys.toList()} :: ${_short(v, 400)}');
    }
    final sorted = groups.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
    for (final e in sorted) {
      print('  ${e.value.toString().padLeft(5)}  ${e.key}');
    }
    if (errors.isNotEmpty) {
      print('  -- errors --');
      for (final e in errors.entries) {
        print('  ${e.value.toString().padLeft(5)}  ${e.key}');
      }
    }
    print('  -- samples --');
    samples.forEach((t, l) {
      for (final s in l) {
        print('  [$t] $s');
      }
    });
  }
  await Hive.close();
  try {
    tmp.deleteSync(recursive: true);
  } catch (_) {}
}
