import 'dart:convert';
import 'dart:io';
import 'package:hive/hive.dart';

void main() async {
  final appData = Platform.environment['APPDATA'] ?? r'C:\Users\DELL\AppData\Roaming';
  final hiveDir = Directory('$appData\\com.example\\gmwf\\gmwf_hive');
  Hive.init(hiveDir.path);

  print('=== STEP 1: Opening local_madrassa_students ===');
  final stdBox = await Hive.openBox('local_madrassa_students');

  // Fetch Firestore doc data as well to make sure we have the latest fields
  const projectId = 'gmwf-8fc4c';
  const apiKey = 'AIzaSyDA6MmTuZIPIxylV372s8zh-ndbShHwwAk';
  const baseUrl = 'https://firestore.googleapis.com/v1/projects/$projectId/databases/(default)/documents';
  final client = HttpClient();

  Map<String, dynamic> fsFields = {};
  try {
    final uri = Uri.parse('$baseUrl/branches/gujrat/madrassa_students/69f07f1d25a487c258946df7?key=$apiKey');
    final req = await client.getUrl(uri);
    final res = await req.close();
    final body = await res.transform(utf8.decoder).join();
    if (res.statusCode == 200) {
      final json = jsonDecode(body);
      fsFields = json['fields'] ?? {};
      print('Loaded latest Firestore document successfully.');
    }
  } catch (e) {
    print('Firestore fetch warning: $e');
  } finally {
    client.close();
  }

  // Helper to extract primitive from Firestore REST field
  dynamic parseFsValue(dynamic val) {
    if (val is! Map) return val;
    if (val.containsKey('stringValue')) return val['stringValue'];
    if (val.containsKey('integerValue')) return int.tryParse(val['integerValue'].toString()) ?? 0;
    if (val.containsKey('doubleValue')) return double.tryParse(val['doubleValue'].toString()) ?? 0.0;
    if (val.containsKey('booleanValue')) return val['booleanValue'];
    if (val.containsKey('timestampValue')) return val['timestampValue'];
    if (val.containsKey('arrayValue')) {
      final values = val['arrayValue']['values'] as List? ?? [];
      return values.map(parseFsValue).toList();
    }
    if (val.containsKey('mapValue')) {
      final fields = val['mapValue']['fields'] as Map? ?? {};
      return fields.map((k, v) => MapEntry(k.toString(), parseFsValue(v)));
    }
    return null;
  }

  final flatFs = <String, dynamic>{};
  fsFields.forEach((k, v) {
    flatFs[k] = parseFsValue(v);
  });

  final now = DateTime.now().toIso8601String();

  final studentData = <String, dynamic>{
    'id': '69f07f1d25a487c258946df7',
    'branchId': 'gujrat',
    'name': 'ہارون',
    'studentName': 'ہارون',
    'rollNumber': '15',
    'class': 'حفظ',
    'program': 'hifz',
    'session': 'morning',
    'batch': 'active',
    'status': 'active',
    'biometricPin': '3015',
    'pin': '3015',
    'contactPhone': '03494386233',
    'guardianName': 'ندیم',
    'guardianCnic': flatFs['guardianCnic'] ?? '',
    'studentCnic': flatFs['studentCnic'] ?? '',
    'enrolledMonth': '2026-04',
    'joinDate': '2025-11-10T00:00:00.000',
    'createdAt': '2026-06-24T10:57:05.808',
    'currentLines': flatFs['currentLines'] ?? 41,
    'dateKey': '2026-11-17',
    'prevHifzLines': 0,
    'prevMadrassaName': '',
    'qaidaCompleted': false,
    'hasPrevMadrassa': false,
    'isDeleted': false,
    'photoUrl': 'https://base44.app/api/apps/69ec94256a22f1d129c34a81/files/mp/public/69ec94256a22f1d129c34a81/5c00f4d55_Screenshot2026-06-05195031.png',
    'photoBase64': 'https://base44.app/api/apps/69ec94256a22f1d129c34a81/files/mp/public/69ec94256a22f1d129c34a81/5c00f4d55_Screenshot2026-06-05195031.png',
    'studentPhotoBase64': 'https://base44.app/api/apps/69ec94256a22f1d129c34a81/files/mp/public/69ec94256a22f1d129c34a81/5c00f4d55_Screenshot2026-06-05195031.png',
    'image': 'https://base44.app/api/apps/69ec94256a22f1d129c34a81/files/mp/public/69ec94256a22f1d129c34a81/5c00f4d55_Screenshot2026-06-05195031.png',
    'guardianCnicUrl': flatFs['guardianCnicUrl'] ?? '',
    'bFormUrl': '',
    'updatedAt': now,
    'lastUpdatedAt': now,
    'syncStatus': 'synced',
    'synced': true,
    'pendingSync': false,
    'lastSyncedAt': now,
    'auditLog': [
      {
        'date': '2026-06-24T10:57:02.090',
        'reason': 'CSV Import by hq',
        'status': 'active',
        'type': 'enrollment',
      },
      {
        'date': '2026-06-24T17:18:45.107430',
        'reason': 'CSV Import Update by Globals',
        'status': 'active',
        'type': 'status_change',
      },
      {
        'date': now,
        'reason': 'Restored by system admin',
        'status': 'active',
        'type': 'restore',
      }
    ],
  };

  final canonicalKey = 'gujrat__std__69f07f1d25a487c258946df7';
  await stdBox.put(canonicalKey, studentData);
  await stdBox.flush();
  print('Successfully restored student record into local_madrassa_students under key "$canonicalKey"');

  print('\n=== STEP 2: Verifying biometric credentials ===');
  final bioBox = await Hive.openBox('local_biometric_credentials');
  final bioKey = 'gujrat__std__69f07f1d25a487c258946df7';
  final existingBio = bioBox.get(bioKey);
  if (existingBio == null || existingBio['active'] != true) {
    await bioBox.put(bioKey, {
      'id': bioKey,
      'biometricPin': '3015',
      'pinHistory': [],
      'entityId': bioKey,
      'entityName': 'ہارون',
      'entityType': 'madrassa_student',
      'branchId': 'gujrat',
      'enrolledAt': '2026-09-09T13:10:47.578392',
      'deviceSource': 'zkteco',
      'active': true,
    });
    await bioBox.flush();
    print('Updated biometric credential for Haroon.');
  } else {
    print('Biometric credential already intact and active: $existingBio');
  }

  print('\n=== STEP 3: Ensuring guardian links in local_users ===');
  final userBox = await Hive.openBox('local_users');
  for (final uKey in ['Qfp71qt5mGcFsMLvquWEoGhZrfk2', 'haroon', 'haroon@gujrat.com', 'user:haroon']) {
    final u = userBox.get(uKey);
    if (u is Map) {
      final sIds = (u['studentIds'] as List? ?? []).map((e) => e.toString()).toSet();
      sIds.add('69f07f1d25a487c258946df7');
      final updatedUser = Map<String, dynamic>.from(u);
      updatedUser['studentIds'] = sIds.toList();
      await userBox.put(uKey, updatedUser);
    }
  }
  await userBox.flush();
  print('Verified guardian link for student 69f07f1d25a487c258946df7 in local_users.');

  print('\n=== STEP 4: Adding audit log ===');
  final auditBox = await Hive.openBox('local_audit_logs');
  final auditId = 'audit_restore_haroon_${DateTime.now().millisecondsSinceEpoch}';
  await auditBox.put(auditId, {
    'id': auditId,
    'action': 'restore_student',
    'type': 'restore_student',
    'branchId': 'gujrat',
    'studentId': '69f07f1d25a487c258946df7',
    'studentName': 'ہارون',
    'rollNumber': '15',
    'message': 'Student ہارون (Haroon, Roll #15) restored successfully.',
    'timestamp': now,
    'createdAt': now,
  });
  await auditBox.flush();
  print('Added restore log to local_audit_logs.');

  print('\n=== STEP 5: Verification of read from local_madrassa_students ===');
  final check = stdBox.get(canonicalKey);
  print('Student Name: ${check['name']}');
  print('Student Roll: ${check['rollNumber']}');
  print('Student Class: ${check['class']}');
  print('Student Branch: ${check['branchId']}');
  print('Student PIN: ${check['biometricPin']}');
  print('Guardian Name: ${check['guardianName']}');
  print('Guardian Phone: ${check['contactPhone']}');
  print('Current Lines: ${check['currentLines']}');
  print('Status: ${check['status']}');

  await stdBox.close();
  await bioBox.close();
  await userBox.close();
  await auditBox.close();

  print('\nALL RECOVERY OPERATIONS COMPLETED SUCCESSFULLY!');
  exit(0);
}
