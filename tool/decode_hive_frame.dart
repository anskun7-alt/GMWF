import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:hive/hive.dart';
import 'package:hive/src/binary/binary_reader_impl.dart';

void main() {
  final appData = Platform.environment['APPDATA'] ?? r'C:\Users\DELL\AppData\Roaming';
  final file = File('$appData\\com.example\\gmwf\\gmwf_hive\\local_madrassa_students.hive');
  final bytes = file.readAsBytesSync();

  final target = 'gujrat__std__69f07f1d25a487c258946df7';
  final targetBytes = utf8.encode(target);

  int keyOffset = -1;
  for (int i = 0; i <= bytes.length - targetBytes.length; i++) {
    bool match = true;
    for (int j = 0; j < targetBytes.length; j++) {
      if (bytes[i + j] != targetBytes[j]) {
        match = false;
        break;
      }
    }
    if (match) {
      keyOffset = i;
      break;
    }
  }

  print('Key offset: $keyOffset');
  // Right after the key string in Hive frame is the value!
  final valOffset = keyOffset + targetBytes.length;

  try {
    final reader = BinaryReaderImpl(bytes.sublist(valOffset), Hive);
    final decoded = reader.read();
    print('SUCCESSFULLY DECODED VALUE FROM HIVE:');
    print(const JsonEncoder.withIndent('  ').convert(decoded));
  } catch (e) {
    print('Direct decode failed at valOffset ($valOffset): $e');
    // Try shifting by a few bytes if there's padding or type byte
    for (int shift = -4; shift <= 10; shift++) {
      if (valOffset + shift < 0) continue;
      try {
        final reader = BinaryReaderImpl(bytes.sublist(valOffset + shift), Hive);
        final decoded = reader.read();
        if (decoded is Map) {
          print('SUCCESSFULLY DECODED VALUE AT SHIFT $shift:');
          print(const JsonEncoder.withIndent('  ').convert(decoded));
          break;
        }
      } catch (_) {}
    }
  }
}
