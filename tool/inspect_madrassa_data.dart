import 'dart:convert';
import 'dart:io';
import 'package:hive/hive.dart';

void main() async {
  final appData = Platform.environment['APPDATA'] ?? r'C:\Users\DELL\AppData\Roaming';
  final hiveDir = Directory('$appData\\com.example\\gmwf\\gmwf_hive');
  Hive.init(hiveDir.path);

  print('=== CHECKING AUDIT LOGS ===');
  final auditBox = await Hive.openBox('local_audit_logs');
  print('Total audit logs: ${auditBox.length}');
  final auditList = <dynamic>[];
  for (final k in auditBox.keys) {
    auditList.add(auditBox.get(k));
  }
  // Sort by timestamp if possible
  for (final log in auditList.reversed.take(40)) {
    print('LOG: $log');
  }

  print('\n=== CHECKING STUDENTS BOX FOR 69f07f1d25a487c258946df7 & 69f07ea3da400ee57cf3b0af ===');
  final stdBox = await Hive.openBox('local_madrassa_students');
  print('Students count in box: ${stdBox.length}');
  
  for (final k in stdBox.keys) {
    final strK = k.toString();
    if (strK.contains('69f07f1d25a487c258946df7') || strK.contains('69f07ea3da400ee57cf3b0af')) {
      print('FOUND KEY $k: ${stdBox.get(k)}');
    }
  }

  // Check if any student has guardian name or phone or cnic matching Nadeem/Haroon
  for (final k in stdBox.keys) {
    final v = stdBox.get(k);
    if (v is Map) {
      final str = v.toString().toLowerCase();
      if (str.contains('haroon') || str.contains('03494386233') || str.contains('ندیم') || str.contains('ہارون')) {
        print('MATCH IN STUDENT RECORD: key=$k => $v');
      }
    }
  }

  // Check school students box just in case!
  final schoolBox = await Hive.openBox('local_school_students');
  print('\nSchool students count: ${schoolBox.length}');
  for (final k in schoolBox.keys) {
    final v = schoolBox.get(k);
    final str = v.toString().toLowerCase();
    if (str.contains('haroon') || str.contains('ہارون') || str.contains('هارون')) {
      print('FOUND IN SCHOOL STUDENTS: key=$k => $v');
    }
  }

  // Check madrassa logs (attendance/daily logs)
  final logsBox = await Hive.openBox('local_madrassa_logs');
  print('\nMadrassa logs count: ${logsBox.length}');
  for (final k in logsBox.keys) {
    final v = logsBox.get(k);
    final str = v.toString().toLowerCase();
    if (str.contains('haroon') || str.contains('ہارون') || str.contains('هارون') || str.contains('69f07f1d') || str.contains('69f07ea3')) {
      print('FOUND IN MADRASSA LOGS: key=$k => $v');
    }
  }

  // Check local_biometric_credentials
  final bioBox = await Hive.openBox('local_biometric_credentials');
  print('\nBiometric credentials count: ${bioBox.length}');
  for (final k in bioBox.keys) {
    final v = bioBox.get(k);
    final str = v.toString().toLowerCase();
    if (str.contains('haroon') || str.contains('ہارون') || str.contains('هارون') || str.contains('69f07f1d') || str.contains('69f07ea3')) {
      print('FOUND IN BIO CREDENTIALS: key=$k => $v');
    }
  }

  exit(0);
}
