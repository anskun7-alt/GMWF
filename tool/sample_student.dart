import 'dart:convert';
import 'dart:io';
import 'package:hive/hive.dart';

void main() async {
  final appData = Platform.environment['APPDATA'] ?? r'C:\Users\DELL\AppData\Roaming';
  final hiveDir = Directory('$appData\\com.example\\gmwf\\gmwf_hive');
  Hive.init(hiveDir.path);

  final stdBox = await Hive.openBox('local_madrassa_students');
  int printed = 0;
  for (final k in stdBox.keys) {
    if (k.toString().startsWith('gujrat__std__')) {
      print('KEY: $k');
      final v = stdBox.get(k);
      if (v is Map) {
        final copy = Map.from(v);
        copy.remove('guardianCnicUrl');
        copy.remove('bFormUrl');
        copy.remove('photoBase64');
        copy.remove('studentPhotoBase64');
        copy.remove('image');
        print(const JsonEncoder.withIndent('  ').convert(copy));
      }
      printed++;
      if (printed >= 2) break;
    }
  }
  exit(0);
}
