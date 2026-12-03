// Read-only look at the nebulization materials on this PC (stock records + movements).
// Copies the Hive files to a temp folder first, so the running app is never touched.
//   dart run tool/audit_nebulization.dart [hiveDir]
import 'dart:io';
import 'package:hive/hive.dart';

class _TsAdapter extends TypeAdapter<dynamic> {
  @override
  final int typeId = 100;
  @override
  dynamic read(BinaryReader reader) => {'seconds': reader.readInt(), 'nanoseconds': reader.readInt()};
  @override
  void write(BinaryWriter writer, dynamic obj) {}
}

Future<void> main(List<String> args) async {
  final src = Directory(args.isNotEmpty
      ? args.first
      : '${Platform.environment['APPDATA']}\\com.example\\gmwf\\gmwf_hive');
  final tmp = await Directory.systemTemp.createTemp('gmwf_neb_audit_');
  for (final b in const ['local_stock_items', 'stock_moves_v1']) {
    final f = File('${src.path}\\$b.hive');
    if (f.existsSync()) f.copySync('${tmp.path}\\$b.hive');
  }
  Hive.init(tmp.path);
  Hive.registerAdapter(_TsAdapter());
  final re = RegExp(r'(nebul|ventolin|salbutamol|saline|ipratropium|atrovent)');
  final items = await Hive.openBox('local_stock_items');
  final ids = <String>{};
  stdout.writeln('== stock records ==');
  for (final k in items.keys) {
    final v = items.get(k);
    if (v is! Map) continue;
    final text = '${v['name']} ${v['formula']} ${v['type']}'.toLowerCase();
    if (!re.hasMatch(text)) continue;
    ids.add((v['medicineId'] ?? v['id'] ?? '').toString());
    stdout.writeln('$k\n   name=${v['name']} | formula=${v['formula']} | type=${v['type']} | dose=${v['dose']} | code=${v['code']}'
        ' | qty=${v['quantity']} raw=${v['quantityRaw']} base=${v['base']} | expiry=${v['expiryDate']}'
        ' | deleted=${v['deleted']} | pool=${v['pool']} | custom=${v['isCustom']}');
  }
  stdout.writeln('\n== movements of those records ==');
  if (File('${tmp.path}\\stock_moves_v1.hive').existsSync()) {
    final moves = await Hive.openBox('stock_moves_v1');
    for (final v in moves.values) {
      if (v is! Map) continue;
      final id = (v['medicineId'] ?? '').toString();
      final name = (v['name'] ?? '').toString().toLowerCase();
      if (!ids.contains(id) && !re.hasMatch(name)) continue;
      stdout.writeln('${v['at']} | ${v['kind']} | delta=${v['delta']} | pool=${v['pool']} | id=$id | name=${v['name']} | ref=${v['ref']} | by=${v['by']}');
    }
  }
  await Hive.close();
  try {
    tmp.deleteSync(recursive: true);
  } catch (_) {}
}
