// lib/services/stock/ledger_export.dart
//
// One download for every Medicine ledger view (user, 2026-12-11: "we should be able to
// download medicine-wise or month-wise reports in Excel and PDF"). A view hands over its
// figures as tables; this file writes them as an Excel workbook (one sheet per table) or as a
// PDF on the GMWF PDF theme (landscape A4, emerald header, gold rule, zebra rows, page numbers).
// Both carry the same title, notes and figures, so the two files always agree.

import 'dart:typed_data';

import 'package:excel/excel.dart' as xl;
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import 'package:gmwf/services/pdf/gmwf_pdf_theme.dart';

enum LedgerExportFormat { excel, pdf }

/// An Excel formula worked out from the Excel row number of its line (shown empty in the PDF).
/// Example: LedgerFormula((r) => 'IF(K$r="","",K$r-J$r)').
class LedgerFormula {
  final String Function(int excelRow) formula;
  const LedgerFormula(this.formula);
}

/// One table of a report. Cells are text or numbers; numbers stay numbers in Excel.
class LedgerTable {
  final String title;
  final List<String> headers;
  final List<List<Object?>> rows;

  /// Column widths in the PDF (relative). Null = even, with the first text column wider.
  final List<double>? widths;

  /// A last row in bold (totals). Not counted in [rows].
  final List<Object?>? totals;

  const LedgerTable({
    required this.title,
    required this.headers,
    required this.rows,
    this.widths,
    this.totals,
  });
}

class LedgerReport {
  /// "Stock sheet", "Medicine history: Brufen 400 mg".
  final String title;

  /// "Gujrat", "Karachi · Saddar".
  final String place;

  /// "01-12-2026 to 11-12-2026".
  final String period;

  /// Short lines under the title (how to read it, warnings).
  final List<String> notes;
  final List<LedgerTable> tables;

  /// File name without the extension ("GMWF_Stock_sheet_gujrat_20261201").
  final String fileBase;

  const LedgerReport({
    required this.title,
    required this.place,
    required this.period,
    required this.tables,
    required this.fileBase,
    this.notes = const [],
  });
}

class LedgerExport {
  LedgerExport._();

  static const String foundation = 'Gulzar Madina Welfare Foundation';

  static String fileName(LedgerReport r, LedgerExportFormat f) {
    final safe = r.fileBase.replaceAll(RegExp(r'[^\w\-]+'), '_');
    return '$safe.${f == LedgerExportFormat.excel ? 'xlsx' : 'pdf'}';
  }

  static String _madeAt(DateTime now) => DateFormat('dd-MM-yyyy, hh:mm a').format(now);

  /// 12 → "12", 2.5 → "2.5", 0.333333 → "0.333".
  static String numText(num v) {
    final d = v.toDouble();
    if (d == d.roundToDouble()) return NumberFormat('#,##0').format(d);
    return d.toStringAsFixed(3).replaceFirst(RegExp(r'0+$'), '').replaceFirst(RegExp(r'\.$'), '');
  }

  static String _cellText(Object? v) =>
      v == null || v is LedgerFormula ? '' : (v is num ? numText(v) : v.toString());

  // ── Excel ───────────────────────────────────────────────────────────────

  static Uint8List excelBytes(LedgerReport r, {DateTime? now}) {
    final excel = xl.Excel.createExcel();
    xl.TextCellValue t(Object? v) => xl.TextCellValue((v ?? '').toString());
    var row = 0; // Excel row of the line being written (rows start at 1)
    xl.CellValue? cell(Object? v) {
      if (v == null) return t('');
      if (v is LedgerFormula) return xl.FormulaCellValue(v.formula(row));
      if (v is int) return xl.IntCellValue(v);
      if (v is num) {
        final d = v.toDouble();
        return d == d.roundToDouble() ? xl.IntCellValue(d.round()) : xl.DoubleCellValue(d);
      }
      return t(v);
    }

    String sheetName(String title, Set<String> used) {
      var n = title.replaceAll(RegExp(r'[\[\]\*\?/\\:]'), ' ').trim();
      if (n.isEmpty) n = 'Sheet';
      if (n.length > 31) n = n.substring(0, 31).trim();
      var out = n;
      var i = 2;
      while (used.contains(out.toLowerCase())) {
        final suffix = ' ($i)';
        out = (n.length + suffix.length > 31 ? n.substring(0, 31 - suffix.length) : n) + suffix;
        i++;
      }
      used.add(out.toLowerCase());
      return out;
    }

    final used = <String>{};
    final tables = r.tables.isEmpty ? [const LedgerTable(title: 'Report', headers: [], rows: [])] : r.tables;
    for (var ti = 0; ti < tables.length; ti++) {
      final table = tables[ti];
      final name = sheetName(table.title, used);
      if (ti == 0) excel.rename('Sheet1', name);
      final s = excel[name];
      row = 0;
      // [row] is the Excel row number of the line while its cells are made.
      void add(List<Object?> values) {
        row++;
        s.appendRow([for (final v in values) cell(v)]);
      }

      add(['$foundation - ${r.title}']);
      add(['${r.place}    ${r.period}    Made: ${_madeAt(now ?? DateTime.now())}']);
      if (ti == 0) {
        for (final n in r.notes) {
          add([n]);
        }
      }
      if (tables.length > 1) add([table.title]);
      add(['']);
      if (table.headers.isNotEmpty) add(table.headers);
      for (final line in table.rows) {
        add(line);
      }
      if (table.totals != null) add(table.totals!);
    }
    final bytes = excel.encode();
    return Uint8List.fromList(bytes ?? const []);
  }

  // ── PDF ─────────────────────────────────────────────────────────────────

  static Future<Uint8List> pdfBytes(LedgerReport r, {GmwfPdfFonts? fonts, DateTime? now}) async {
    final f = fonts ?? await GmwfPdfFonts.load();
    final made = _madeAt(now ?? DateTime.now());
    final doc = pw.Document(theme: f.theme, title: '$foundation - ${r.title}', author: foundation);

    pw.Widget header(pw.Context ctx) => pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.stretch,
          children: [
            pw.Container(
              color: GmwfPdfColors.brand,
              padding: const pw.EdgeInsets.symmetric(horizontal: 14, vertical: 9),
              child: pw.Row(
                crossAxisAlignment: pw.CrossAxisAlignment.end,
                children: [
                  pw.Expanded(
                    child: pw.Column(
                      crossAxisAlignment: pw.CrossAxisAlignment.start,
                      children: [
                        pw.Text(foundation, style: f.style(8.5, semi: true, color: GmwfPdfColors.brandOnDark)),
                        pw.SizedBox(height: 2),
                        pw.Text(r.title, style: f.style(14, b: true, color: GmwfPdfColors.white)),
                      ],
                    ),
                  ),
                  pw.Column(
                    crossAxisAlignment: pw.CrossAxisAlignment.end,
                    children: [
                      pw.Text(r.place, style: f.style(10, b: true, color: GmwfPdfColors.white)),
                      pw.SizedBox(height: 2),
                      pw.Text(r.period, style: f.style(9, color: GmwfPdfColors.brandOnDark)),
                    ],
                  ),
                ],
              ),
            ),
            GmwfPdf.goldRule(),
            pw.SizedBox(height: 8),
          ],
        );

    pw.Widget footer(pw.Context ctx) => pw.Container(
          margin: const pw.EdgeInsets.only(top: 6),
          padding: const pw.EdgeInsets.only(top: 4),
          decoration: const pw.BoxDecoration(
            border: pw.Border(top: pw.BorderSide(color: GmwfPdfColors.border, width: 0.5)),
          ),
          child: pw.Row(
            children: [
              pw.Expanded(child: pw.Text('Made $made · figures from this PC', style: f.style(7.5, color: GmwfPdfColors.muted))),
              pw.Text('Page ${ctx.pageNumber} of ${ctx.pagesCount}', style: f.style(7.5, color: GmwfPdfColors.muted)),
            ],
          ),
        );

    List<pw.Widget> table(LedgerTable t) {
      final cols = t.headers.length;
      final numeric = <int>{};
      for (var i = 0; i < cols; i++) {
        final vals = [for (final row in t.rows) if (i < row.length && row[i] != null && row[i].toString().isNotEmpty) row[i]];
        if (vals.isNotEmpty && vals.every((v) => v is num)) numeric.add(i);
      }
      final widths = <int, pw.TableColumnWidth>{};
      for (var i = 0; i < cols; i++) {
        final w = (t.widths != null && i < t.widths!.length)
            ? t.widths![i]
            : (numeric.contains(i) ? 1.0 : 2.2);
        widths[i] = pw.FlexColumnWidth(w);
      }
      final data = [
        for (final row in t.rows) [for (var i = 0; i < cols; i++) i < row.length ? _cellText(row[i]) : ''],
      ];
      final align = {
        for (var i = 0; i < cols; i++) i: numeric.contains(i) ? pw.Alignment.centerRight : pw.Alignment.centerLeft,
      };
      final main = pw.TableHelper.fromTextArray(
        headers: t.headers,
        data: data,
        columnWidths: widths,
        headerStyle: f.style(8.5, b: true, color: GmwfPdfColors.brandStrong),
        headerDecoration: const pw.BoxDecoration(color: GmwfPdfColors.brandSoft),
        cellStyle: f.style(9),
        cellPadding: const pw.EdgeInsets.symmetric(horizontal: 5, vertical: 3.5),
        headerAlignments: align,
        cellAlignments: align,
        oddRowDecoration: const pw.BoxDecoration(color: GmwfPdfColors.surface),
        border: const pw.TableBorder(
          horizontalInside: pw.BorderSide(color: GmwfPdfColors.border, width: 0.4),
          bottom: pw.BorderSide(color: GmwfPdfColors.borderStrong, width: 0.6),
          top: pw.BorderSide(color: GmwfPdfColors.borderStrong, width: 0.6),
        ),
      );
      if (t.totals == null) return [main];
      // Totals on their own bold, tinted line under the table, so they never read as a day.
      // Kept as a separate widget (not in a Column with the table): a long table must be able
      // to run onto the next page (a Column cannot split; 2026-12-14 TooManyPagesException).
      final totals = pw.TableHelper.fromTextArray(
        headers: null,
        headerCount: 0,
        data: [
          [for (var i = 0; i < cols; i++) i < t.totals!.length ? _cellText(t.totals![i]) : ''],
        ],
        columnWidths: widths,
        cellStyle: f.style(9, b: true, color: GmwfPdfColors.brandStrong),
        cellPadding: const pw.EdgeInsets.symmetric(horizontal: 5, vertical: 4),
        cellAlignments: align,
        cellDecoration: (_, _, _) => const pw.BoxDecoration(color: GmwfPdfColors.accentSoft),
        border: const pw.TableBorder(bottom: pw.BorderSide(color: GmwfPdfColors.accent, width: 0.8)),
      );
      return [main, totals];
    }

    doc.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4.landscape,
        margin: const pw.EdgeInsets.fromLTRB(24, 20, 24, 18),
        header: header,
        footer: footer,
        build: (ctx) => [
          for (final n in r.notes)
            pw.Padding(
              padding: const pw.EdgeInsets.only(bottom: 3),
              child: pw.Text(n, style: f.style(8.5, color: GmwfPdfColors.text2)),
            ),
          if (r.notes.isNotEmpty) pw.SizedBox(height: 6),
          for (final t in r.tables) ...[
            if (r.tables.length > 1 || t.title.isNotEmpty)
              pw.Padding(
                padding: const pw.EdgeInsets.only(top: 4, bottom: 4),
                child: pw.Text(t.title, style: f.style(10.5, b: true, color: GmwfPdfColors.brand)),
              ),
            if (t.rows.isEmpty && t.totals == null)
              pw.Text('Nothing in this period.', style: f.style(8.5, color: GmwfPdfColors.muted))
            else
              ...table(t),
            pw.SizedBox(height: 10),
          ],
        ],
      ),
    );
    return doc.save();
  }
}
