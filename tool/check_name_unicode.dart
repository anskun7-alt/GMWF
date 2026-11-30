import 'dart:convert';
import 'dart:io';

void main() async {
  // Check Firestore
  const projectId = 'gmwf-8fc4c';
  const apiKey = 'AIzaSyDA6MmTuZIPIxylV372s8zh-ndbShHwwAk';
  const baseUrl = 'https://firestore.googleapis.com/v1/projects/$projectId/databases/(default)/documents';
  final client = HttpClient();

  final uri = Uri.parse('$baseUrl/branches/gujrat/madrassa_students/69f07f1d25a487c258946df7?key=$apiKey');
  final req = await client.getUrl(uri);
  final res = await req.close();
  final body = await res.transform(utf8.decoder).join();
  final json = jsonDecode(body);
  final name = json['fields']?['name']?['stringValue'] ?? '';
  print('Firestore name: $name');
  print('Runes: ${name.runes.map((r) => 'U+${r.toRadixString(16).padLeft(4, '0')}').join(' ')}');

  // Check Hive file raw binary
  final appData = Platform.environment['APPDATA'] ?? r'C:\Users\DELL\AppData\Roaming';
  final file = File('$appData\\com.example\\gmwf\\gmwf_hive\\local_madrassa_students.hive');
  final raf = file.openSync(mode: FileMode.read);
  final len = raf.lengthSync();
  final bytes = raf.readSync(len);
  raf.closeSync();

  final text = utf8.decode(bytes, allowMalformed: true);
  if (text.contains('هارون')) {
    print('Found "هارون" in local_madrassa_students.hive');
  }

  client.close();
  exit(0);
}
