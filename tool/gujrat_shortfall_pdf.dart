// One-off: Gujrat dispensary — medicines where the shelf has less than the app
// (count of 10-12-2026). Run: dart run tool/gujrat_shortfall_pdf.dart
import 'dart:io';

import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

const rows = [
  ['Vitamin B-complex (BC)', 'TAB-076', '—', 775, 400],
  ['Disposable Syringe 3cc', 'SRG-996', '3cc', 393, 80],
  ['Dexamethasone (Decadron) tablet', 'TAB-024', '0.5 mg', 1021, 800],
  ['Multivitamin', 'TAB-056', '—', 828, 700],
  ['Doxycycline (Vibramycin) capsule', 'CAP-305', '100 mg', 99, 64],
  ['Antacid (Similone) syrup', 'SYP-403', '15 ml', 199, 190],
  ['Carminative Mixture (Colic Syrup)', 'SYP-404', '15 ml', 47, 40],
  ['Orphenadrine + Paracetamol (Nubrul Forte)', 'TAB-060', '35 mg / 450 mg', 440, 437],
  ['Sodium Acid Citrate syrup', 'SYP-422', '15 ml', 29, 27],
  ['Ciprofloxacin (Novidat)', 'TAB-020', '250 mg', 177, 176],
  ['Levofloxacin (Leflox)', 'TAB-041', '250 mg', 125, 124],
];

Future<void> main() async {
  final reg = pw.Font.ttf(File('assets/fonts/Inter-Regular.ttf').readAsBytesSync().buffer.asByteData());
  final bold = pw.Font.ttf(File('assets/fonts/Inter-Bold.ttf').readAsBytesSync().buffer.asByteData());
  const emerald = PdfColor.fromInt(0xFF065F46);
  const gold = PdfColor.fromInt(0xFFD4A017);
  const soft = PdfColor.fromInt(0xFFECFDF5);

  int total = 0;
  for (final r in rows) {
    total += (r[3] as int) - (r[4] as int);
  }

  final doc = pw.Document(theme: pw.ThemeData.withFont(base: reg, bold: bold));
  doc.addPage(pw.Page(
    pageFormat: PdfPageFormat.a4,
    margin: const pw.EdgeInsets.all(32),
    build: (ctx) => pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
      pw.Text('Gulzar Madina Welfare Foundation',
          style: pw.TextStyle(font: bold, fontSize: 16, color: emerald)),
      pw.SizedBox(height: 2),
      pw.Text('Gujrat dispensary — medicines short on the shelf',
          style: pw.TextStyle(font: bold, fontSize: 12)),
      pw.SizedBox(height: 4),
      pw.Container(height: 2, width: 120, color: gold),
      pw.SizedBox(height: 8),
      pw.Text(
          'Physical count of 10-12-2026 compared with the app. For these medicines the app shows more than '
          'the shelf holds. "To add on shelf" = how many must be put on the shelf so it matches the app.',
          style: const pw.TextStyle(fontSize: 9)),
      pw.SizedBox(height: 12),
      pw.TableHelper.fromTextArray(
        headers: ['#', 'Medicine', 'Barcode', 'Dose', 'App', 'Shelf', 'To add on shelf'],
        data: [
          for (var i = 0; i < rows.length; i++)
            [
              '${i + 1}',
              rows[i][0],
              rows[i][1],
              rows[i][2],
              '${rows[i][3]}',
              '${rows[i][4]}',
              '${(rows[i][3] as int) - (rows[i][4] as int)}',
            ],
          ['', 'Total', '', '', '', '', '$total'],
        ],
        headerStyle: pw.TextStyle(font: bold, fontSize: 9, color: PdfColors.white),
        headerDecoration: const pw.BoxDecoration(color: emerald),
        cellStyle: const pw.TextStyle(fontSize: 9),
        oddRowDecoration: const pw.BoxDecoration(color: soft),
        cellAlignments: {
          0: pw.Alignment.center,
          4: pw.Alignment.centerRight,
          5: pw.Alignment.centerRight,
          6: pw.Alignment.centerRight,
        },
        columnWidths: {
          0: const pw.FixedColumnWidth(20),
          1: const pw.FlexColumnWidth(4),
          2: const pw.FixedColumnWidth(55),
          3: const pw.FixedColumnWidth(70),
          4: const pw.FixedColumnWidth(38),
          5: const pw.FixedColumnWidth(38),
          6: const pw.FixedColumnWidth(60),
        },
      ),
      pw.SizedBox(height: 10),
      pw.Text(
          'Doxycycline: only the CAP-305 batch (99 in the app) is short; the CAP-0C2 batch (64) matches.',
          style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey700)),
    ]),
  ));
  final out = File('docs/GUJRAT_SHELF_SHORT_2026-12-10.pdf');
  await out.writeAsBytes(await doc.save());
  print('Wrote ${out.path} (total $total)');
}
