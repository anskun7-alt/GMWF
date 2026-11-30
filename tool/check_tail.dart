import 'dart:convert';
import 'dart:io';

void main() {
  final appData = Platform.environment['APPDATA'] ?? r'C:\Users\DELL\AppData\Roaming';
  final file = File('$appData\\com.example\\gmwf\\gmwf_hive\\local_madrassa_students.hive');
  // Open with shared read mode
  final raf = file.openSync(mode: FileMode.read);
  final len = raf.lengthSync();
  print('local_madrassa_students.hive length: $len');

  // Read last 4000 bytes
  final start = (len - 4000).clamp(0, len);
  raf.setPositionSync(start);
  final bytes = raf.readSync(len - start);
  raf.closeSync();

  final text = utf8.decode(bytes, allowMalformed: true);
  if (text.contains('69f07f1d25a487c258946df7')) {
    print('CONFIRMED! 69f07f1d25a487c258946df7 IS IN THE LATEST BYTES AT THE TAIL OF THE FILE!');
  } else {
    print('Not in the last 4000 bytes, searching entire file with shared read...');
    final fullRaf = file.openSync(mode: FileMode.read);
    final allBytes = fullRaf.readSync(len);
    fullRaf.closeSync();
    final fullText = utf8.decode(allBytes, allowMalformed: true);
    final count = '69f07f1d25a487c258946df7'.allMatches(fullText).length;
    print('Found $count matches in entire file.');
  }
  exit(0);
}
