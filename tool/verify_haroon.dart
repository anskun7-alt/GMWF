import 'dart:io';
import 'package:hive/hive.dart';

void main() async {
  final appData = Platform.environment['APPDATA'] ?? r'C:\Users\DELL\AppData\Roaming';
  final hiveDir = Directory('$appData\\com.example\\gmwf\\gmwf_hive');
  Hive.init(hiveDir.path);

  final stdBox = await Hive.openBox('local_madrassa_students');
  
  // Test reading all active students for gujrat branch like MadrassaLocalStorage.getAllStudentsCached does
  final cleanBranch = 'gujrat';
  final prefix = '${cleanBranch}__std__';

  final gujratStudents = stdBox.keys.where((k) {
    final str = k.toString();
    return str.startsWith(prefix);
  }).map((k) {
    final raw = stdBox.get(k);
    if (raw is Map) {
      final m = Map<String, dynamic>.from(raw);
      m['key'] = k;
      return m;
    }
    return null;
  }).whereType<Map<String, dynamic>>().where((s) {
    final name = (s['name']?.toString() ?? '').trim();
    final isDeleted = s['isDeleted'] == true ||
        s['deleted'] == true ||
        s['status']?.toString().toLowerCase() == 'deleted';
    return name.isNotEmpty && !isDeleted;
  }).toList();

  print('Total active Gujrat students found: ${gujratStudents.length}');
  final haroon = gujratStudents.firstWhere(
    (s) => s['name'] == 'ہارون' || s['id'] == '69f07f1d25a487c258946df7',
    orElse: () => {},
  );

  if (haroon.isNotEmpty) {
    print('SUCCESS! Haroon is present in the active student list:');
    print('  Key: ${haroon['key']}');
    print('  ID: ${haroon['id']}');
    print('  Name: ${haroon['name']}');
    print('  Roll Number: ${haroon['rollNumber']}');
    print('  Class: ${haroon['class']}');
    print('  Branch: ${haroon['branchId']}');
    print('  Biometric PIN: ${haroon['biometricPin']}');
    print('  Guardian: ${haroon['guardianName']}');
    print('  Contact: ${haroon['contactPhone']}');
    print('  Attendance lines today: ${haroon['currentLines']}');
    print('  Photo URL: ${haroon['photoUrl']}');
  } else {
    print('ERROR: Haroon not found in active student list!');
  }

  await stdBox.close();
  exit(0);
}
