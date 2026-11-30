import 'dart:io';
import 'dart:typed_data';

void main() {
  final appData = Platform.environment['APPDATA'] ?? r'C:\Users\DELL\AppData\Roaming';
  final file = File('$appData\\com.example\\gmwf\\gmwf_hive\\local_madrassa_students.hive');
  final bytes = file.readAsBytesSync();
  print('local_madrassa_students.hive size: ${bytes.length} bytes');

  final targetId = '69f07f1d25a487c258946df7';
  final targetBytes = targetId.codeUnits;

  final matches = <int>[];
  for (int i = 0; i <= bytes.length - targetBytes.length; i++) {
    bool match = true;
    for (int j = 0; j < targetBytes.length; j++) {
      if (bytes[i + j] != targetBytes[j]) {
        match = false;
        break;
      }
    }
    if (match) {
      matches.add(i);
    }
  }

  print('Found ${matches.length} matches for $targetId in raw file:');
  for (final offset in matches) {
    final start = (offset - 200).clamp(0, bytes.length);
    final end = (offset + 1200).clamp(0, bytes.length);
    final slice = bytes.sublist(start, end);
    print('\n================ Offset: $offset ================');
    print(printableString(slice));
  }
}

String printableString(List<int> bytes) {
  final buffer = StringBuffer();
  for (final b in bytes) {
    if ((b >= 32 && b <= 126) || b == 10 || b == 13 || b == 9) {
      buffer.writeCharCode(b);
    } else if (b > 126) {
      // Could be UTF-8 Urdu characters! Let's decode if possible
      buffer.write('\\x${b.toRadixString(16).padLeft(2, '0')}');
    } else {
      buffer.write(' ');
    }
  }
  return buffer.toString();
}
