import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:hive/hive.dart';

void main() async {
  final appData = Platform.environment['APPDATA'] ?? r'C:\Users\DELL\AppData\Roaming';
  final hiveDir = Directory('$appData\\com.example\\gmwf\\gmwf_hive');
  print('Scanning Hive Directory: ${hiveDir.path}');

  if (!hiveDir.existsSync()) {
    print('Directory does not exist!');
    return;
  }

  // 1. First scan all raw .hive files for any occurrences of "haroon"
  print('=== STEP 1: Scanning raw bytes of all .hive files ===');
  final hiveFiles = hiveDir.listSync().whereType<File>().where((f) => f.path.endsWith('.hive')).toList();
  for (final file in hiveFiles) {
    try {
      final bytes = file.readAsBytesSync();
      // Search for 'haroon' case-insensitively in ASCII / Latin-1 / UTF-8
      final lowerString = asciiString(bytes).toLowerCase();
      if (lowerString.contains('haroon')) {
        print('Found "haroon" in raw file: ${file.path.split(Platform.pathSeparator).last}');
        // Print surrounding context
        int idx = 0;
        while (true) {
          idx = lowerString.indexOf('haroon', idx);
          if (idx == -1) break;
          final start = (idx - 100).clamp(0, bytes.length);
          final end = (idx + 300).clamp(0, bytes.length);
          final snippet = printableString(bytes.sublist(start, end));
          print('--- Snippet around offset $idx in ${file.path.split(Platform.pathSeparator).last} ---');
          print(snippet);
          print('-------------------------------------------------------');
          idx += 6;
        }
      }
    } catch (e) {
      print('Error reading ${file.path}: $e');
    }
  }

  // 2. Open Hive and check live boxes
  print('\n=== STEP 2: Checking live Hive boxes ===');
  Hive.init(hiveDir.path);
  final candidateBoxes = [
    'local_madrassa_students',
    'local_biometric_credentials',
    'local_audit_logs',
    'sync_queue',
    'realtime_outbox',
    'local_madrassa_logs',
    'local_madrassa_fees',
    'branch_data_cache',
    'dead_letter_queue',
    'local_users',
    'local_employees'
  ];

  for (final boxName in candidateBoxes) {
    try {
      final box = await Hive.openBox(boxName);
      print('Checking live box: $boxName (keys: ${box.length})');
      for (final k in box.keys) {
        final val = box.get(k);
        final s = val.toString().toLowerCase();
        if (s.contains('haroon')) {
          print('MATCH IN BOX [$boxName] key: $k');
          print('VALUE: $val');
        }
      }
      await box.close();
    } catch (e) {
      print('Could not open box $boxName: $e');
    }
  }

  // 3. Query Firestore via REST
  print('\n=== STEP 3: Querying Firestore ===');
  const projectId = 'gmwf-8fc4c';
  const apiKey = 'AIzaSyDA6MmTuZIPIxylV372s8zh-ndbShHwwAk';
  const baseUrl = 'https://firestore.googleapis.com/v1/projects/$projectId/databases/(default)/documents';

  final client = HttpClient();
  final branches = ['gujrat', 'karachi', 'saddar', 'haji', 'head_office'];
  for (final b in branches) {
    try {
      final uri = Uri.parse('$baseUrl/branches/$b/madrassa_students?pageSize=300&key=$apiKey');
      final req = await client.getUrl(uri);
      final res = await req.close();
      final body = await res.transform(utf8.decoder).join();
      if (body.toLowerCase().contains('haroon')) {
        print('MATCH IN FIRESTORE branches/$b/madrassa_students!');
        final json = jsonDecode(body);
        print(const JsonEncoder.withIndent('  ').convert(json));
      } else {
        print('No match in Firestore branches/$b/madrassa_students (HTTP ${res.statusCode})');
      }
    } catch (e) {
      print('Firestore error for $b: $e');
    }
  }

  client.close();
  print('\n=== Search complete ===');
  exit(0);
}

String asciiString(List<int> bytes) {
  final buffer = StringBuffer();
  for (final b in bytes) {
    if (b >= 32 && b <= 126) {
      buffer.writeCharCode(b);
    } else {
      buffer.write('.');
    }
  }
  return buffer.toString();
}

String printableString(List<int> bytes) {
  final buffer = StringBuffer();
  for (final b in bytes) {
    if ((b >= 32 && b <= 126) || b == 10 || b == 13 || b == 9) {
      buffer.writeCharCode(b);
    } else {
      buffer.write(' ');
    }
  }
  return buffer.toString();
}
