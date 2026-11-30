import 'dart:convert';
import 'dart:io';

void main() async {
  const projectId = 'gmwf-8fc4c';
  const apiKey = 'AIzaSyDA6MmTuZIPIxylV372s8zh-ndbShHwwAk';
  const baseUrl = 'https://firestore.googleapis.com/v1/projects/$projectId/databases/(default)/documents';
  final client = HttpClient();

  final uri = Uri.parse('$baseUrl/branches/gujrat/madrassa_students/69f07f1d25a487c258946df7?key=$apiKey');
  final req = await client.getUrl(uri);
  final res = await req.close();
  final body = await res.transform(utf8.decoder).join();
  print('HTTP ${res.statusCode}:');
  print(body);
  client.close();
}
