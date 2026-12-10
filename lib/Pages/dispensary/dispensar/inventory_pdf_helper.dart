// lib/pages/dispensary/dispensar/inventory_pdf_helper.dart

import 'package:gmwf/utils/quiet_log.dart';
import 'package:gmwf/services/master_proforma_service.dart';
import 'dart:io';
import 'dart:typed_data';
import 'package:excel/excel.dart' as xl;
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart' show rootBundle;
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart' show BuildContext;
import '../../../widgets/file_action_helper.dart';
import '../../../services/pdf/gmwf_pdf_theme.dart';

class InventoryPdfHelper {
  // ── Asset loader ─────────────────────────────────────────────────────────
  static Future<Uint8List> _loadAsset(String path) async {
    try {
      final data = await rootBundle.load(path);
      return data.buffer.asUint8List();
    } catch (_) {
      return Uint8List(0);
    }
  }

  // ── Type helpers ──────────────────────────────────────────────────────────
  static const _typeOrder = [
    'Tablet', 'Capsule', 'Syrup', 'Injection', 'Infusion',
    'Drip', 'Drip Set', 'Syringe', 'Cannula', 'Needle', 'Nebulization',
  ];

  static int _typeIdx(String t) {
    final i = _typeOrder.indexOf(t);
    return i == -1 ? 99 : i;
  }

  static String _typeLabel(String type) => switch (type) {
        'Tablet'       => 'TABLETS',
        'Capsule'      => 'CAPSULES',
        'Syrup'        => 'SYRUPS',
        'Injection'    => 'INJECTIONS',
        'Infusion'     => 'INFUSIONS',
        'Drip'         => 'INFUSIONS',
        'Drip Set'     => 'DRIP SETS',
        'Syringe'      => 'SYRINGES',
        'Cannula'      => 'CANNULAS',
        'Needle'       => 'NEEDLES',
        'Nebulization' => 'NEBULIZATIONS',
        _              => type.toUpperCase(),
      };

  static String _typeAbbrev(String type) => switch (type) {
        'Tablet'       => 'Tab.',
        'Capsule'      => 'Cap.',
        'Syrup'        => 'Syr.',
        'Injection'    => 'Inj.',
        'Infusion'     => 'Inf.',
        'Drip'         => 'Inf.',
        'Drip Set'     => 'D.Set',
        'Syringe'      => 'Syg.',
        'Cannula'      => 'Can.',
        'Needle'       => 'Ndl.',
        'Nebulization' => 'Neb.',
        _              => type,
      };

  static String _fmtQty(int qty) => NumberFormat('#,###').format(qty);

  // Rule shorthand — always use BoxDecoration.color, never the color: param
  // alongside decoration:, to avoid the Flutter/PDF assertion crash.
  static pw.BoxDecoration _border({PdfColor? bg}) => pw.BoxDecoration(
        color: bg,
        border: pw.Border.all(color: GmwfPdfColors.border, width: 0.4),
      );

  // ══════════════════════════════════════════════════════════════════════════
  // MAIN EXPORT
  // ══════════════════════════════════════════════════════════════════════════
  static Future<Map<String, dynamic>?> exportInventoryChecklistPdf({
    required List<Map<String, dynamic>> items,
    required String branchName,
    BuildContext? context,
  }) async {
    final pdfBytes = await buildInventoryChecklistBytes(
        items: items, branchName: branchName);

    // ── Save via file picker ──────────────────────────────────────────────
    final safeDate   = DateFormat('yyyy-MM-dd').format(DateTime.now());
    final safeBranch = branchName
        .replaceAll(RegExp(r'[^\w\s\-]'), '')
        .replaceAll(' ', '_')
        .toLowerCase();
    final fileName = 'inventory_checklist_${safeBranch}_$safeDate.pdf';

    String? path;
    try {
      path = await FilePicker.platform.saveFile(
        dialogTitle:       'Save Inventory Checklist PDF',
        fileName:          fileName,
        bytes:             pdfBytes,
        type:              FileType.custom,
        allowedExtensions: ['pdf'],
      );
    } catch (e, st) { logQuiet(e, st, 'inventory_pdf_helper#1'); }

    final result = {'path': path, 'bytes': pdfBytes, 'name': fileName};
    if (context != null && context.mounted) {
      FileActionHelper.showFileOptions(
        context,
        filePath: path,
        bytes: pdfBytes,
        fileName: fileName,
        title: 'Inventory Checklist PDF Ready',
      );
    }
    return result;
  }

  /// Type priority, then name: the order of the checklist PDF and Excel.
  static List<Map<String, dynamic>> _sortForChecklist(List<Map<String, dynamic>> items) =>
      [...items]..sort((a, b) {
          final ta = (a['type'] ?? '').toString();
          final tb = (b['type'] ?? '').toString();
          final c  = _typeIdx(ta).compareTo(_typeIdx(tb));
          if (c != 0) return c;
          return (a['name'] ?? '')
              .toString()
              .toLowerCase()
              .compareTo((b['name'] ?? '').toString().toLowerCase());
        });

  /// The same checklist as the PDF, as an Excel sheet (user, 2026-12-10):
  /// same rows, order and columns, plus an empty "Physical count" column to fill in.
  static Uint8List? buildInventoryChecklistExcelBytes({
    required List<Map<String, dynamic>> items,
    required String branchName,
  }) {
    final sorted = _sortForChecklist(items);
    final excel = xl.Excel.createExcel();
    excel.rename('Sheet1', 'Inventory');
    final sheet = excel['Inventory'];
    xl.TextCellValue t(Object? v) => xl.TextCellValue((v ?? '').toString());
    final bold = xl.CellStyle(bold: true);

    final totalQty = sorted.fold<int>(0, (s, b) => s + ((b['quantity'] as int?) ?? 0));
    final lowCount = sorted.where((b) => ((b['quantity'] as int?) ?? 0) < 10).length;
    sheet.appendRow([t('Inventory checklist'), t(branchName)]);
    sheet.appendRow([t('Date'), t(DateFormat('dd-MM-yyyy, hh:mm a').format(DateTime.now()))]);
    sheet.appendRow([t('Medicines'), xl.IntCellValue(sorted.length)]);
    sheet.appendRow([t('Total units'), xl.IntCellValue(totalQty)]);
    sheet.appendRow([t('Low stock (< 10 units)'), xl.IntCellValue(lowCount)]);
    sheet.appendRow(<xl.CellValue?>[]);

    const headers = ['No.', 'Group', 'Medicine', 'Barcode', 'Form', 'Dose', 'In stock', 'Physical count', 'Low stock'];
    sheet.appendRow([for (final h in headers) t(h)]);
    final headerRow = sheet.maxRows - 1;
    for (var c = 0; c < headers.length; c++) {
      sheet.cell(xl.CellIndex.indexByColumnRow(columnIndex: c, rowIndex: headerRow)).cellStyle = bold;
    }

    var idx = 0;
    for (final item in sorted) {
      final type = (item['type'] ?? '').toString();
      final qty = (item['quantity'] as int?) ?? 0;
      idx++;
      sheet.appendRow([
        xl.IntCellValue(idx),
        t(_typeLabel(type)),
        t(item['name']),
        t(MasterProformaService.displayBarcode((item['barcode'] ?? item['code'] ?? '').toString(), type)),
        t(type),
        t(item['dose']),
        xl.IntCellValue(qty),
        null,
        t(qty < 10 ? 'Low' : ''),
      ]);
    }
    sheet.setColumnWidth(1, 16);
    sheet.setColumnWidth(2, 40);
    sheet.setColumnWidth(3, 14);
    sheet.setColumnWidth(5, 14);
    sheet.setColumnWidth(7, 16);

    final bytes = excel.encode();
    return bytes == null ? null : Uint8List.fromList(bytes);
  }

  /// Saves the checklist as an .xlsx file where the user picks. Returns the path, or null.
  static Future<String?> exportInventoryChecklistExcel({
    required List<Map<String, dynamic>> items,
    required String branchName,
  }) async {
    final bytes = buildInventoryChecklistExcelBytes(items: items, branchName: branchName);
    if (bytes == null) throw StateError('The Excel file could not be made');
    final safeDate   = DateFormat('yyyy-MM-dd').format(DateTime.now());
    final safeBranch = branchName
        .replaceAll(RegExp(r'[^\w\s\-]'), '')
        .replaceAll(' ', '_')
        .toLowerCase();
    final fileName = 'inventory_checklist_${safeBranch}_$safeDate.xlsx';
    final out = await FilePicker.platform.saveFile(
      dialogTitle:       'Save Inventory Checklist Excel',
      fileName:          fileName,
      bytes:             bytes,
      type:              FileType.custom,
      allowedExtensions: ['xlsx'],
    );
    if (out == null) return null;
    // On desktop the picker only returns a path; write the file there.
    if (!kIsWeb && !Platform.isAndroid && !Platform.isIOS) {
      await File(out).writeAsBytes(bytes, flush: true);
    }
    return out;
  }

  /// Builds the checklist PDF (GMWF look) without saving it.
  static Future<Uint8List> buildInventoryChecklistBytes({
    required List<Map<String, dynamic>> items,
    required String branchName,
  }) async {
    final fonts = await GmwfPdfFonts.load();
    // ── Logo ─────────────────────────────────────────────────────────────
    final logoBytes = await _loadAsset('assets/logo/gmwf-1.webp');
    final pw.MemoryImage? logo =
        logoBytes.isNotEmpty ? pw.MemoryImage(logoBytes) : null;

    // ── Sort: type priority → name alphabetically ─────────────────────────
    final sorted = _sortForChecklist(items);

    // ── Metadata ──────────────────────────────────────────────────────────
    final dateStr  = DateFormat('dd-MM-yyyy').format(DateTime.now());
    final timeStr  = DateFormat('hh:mm a').format(DateTime.now());
    final totalMed = sorted.length;
    final totalQty = sorted.fold<int>(
        0, (s, b) => s + ((b['quantity'] as int?) ?? 0));
    final lowCount =
        sorted.where((b) => ((b['quantity'] as int?) ?? 0) < 10).length;

    // ── Column widths (A4 usable ≈ 563 pt with 16 pt margins) ────────────
    const double colNo       = 20;
    const double colName     = 180;
    const double colBarcode  = 85;
    const double colType     = 55;
    const double colDose     = 65;
    const double colQty      = 50;
    const double colPhysical = 68;

    // ── Cell builders ─────────────────────────────────────────────────────

    // Header cell: bold, dark background, white text
    pw.Widget hCell(String text, double w,
        {pw.Alignment align = pw.Alignment.centerLeft}) {
      return pw.Container(
        width: w,
        padding: const pw.EdgeInsets.symmetric(horizontal: 4, vertical: 5),
        decoration: pw.BoxDecoration(
          color: GmwfPdfColors.brand,
          border: pw.Border.all(color: GmwfPdfColors.brandStrong, width: 0.4),
        ),
        alignment: align,
        child: pw.Text(
          text,
          style: pw.TextStyle(
            color: GmwfPdfColors.white,
            fontSize: 7,
            fontWeight: pw.FontWeight.bold,
          ),
        ),
      );
    }

    // Data cell: plain text, light border, optional shading
    pw.Widget dCell(String text, double w,
        {pw.Alignment align = pw.Alignment.centerLeft,
        PdfColor? bg,
        pw.TextStyle? style}) {
      return pw.Container(
        width: w,
        height: 20,
        padding: const pw.EdgeInsets.symmetric(horizontal: 4, vertical: 2),
        decoration: _border(bg: bg),
        alignment: align,
        child: pw.Text(
          text,
          overflow: pw.TextOverflow.clip,
          maxLines: 1,
          style: style ??
              const pw.TextStyle(color: GmwfPdfColors.ink, fontSize: 7.5),
        ),
      );
    }

    // Physical stock cell: empty bordered box for manual writing
    pw.Widget stockBox(double w, {PdfColor? bg}) {
      return pw.Container(
        width: w,
        height: 20,
        decoration: _border(bg: bg),
        padding: const pw.EdgeInsets.all(3),
        child: pw.Container(
          decoration: pw.BoxDecoration(
            border: pw.Border.all(color: GmwfPdfColors.text2, width: 0.6),
          ),
        ),
      );
    }

    // Type group separator: grey background, bold label
    const double totalRowW =
        colNo + colName + colBarcode + colType + colDose + colQty + colPhysical;

    pw.Widget typeHeader(String type) {
      return pw.Container(
        width: totalRowW,
        padding: const pw.EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: pw.BoxDecoration(
          color: GmwfPdfColors.brandSoft,
          border: pw.Border(
            top: const pw.BorderSide(color: GmwfPdfColors.brandLine, width: 0.5),
            bottom: const pw.BorderSide(color: GmwfPdfColors.brandLine, width: 0.5),
          ),
        ),
        child: pw.Text(
          '  ${_typeLabel(type)}',
          style: pw.TextStyle(
            fontSize: 7,
            fontWeight: pw.FontWeight.bold,
            color: GmwfPdfColors.brand,
          ),
        ),
      );
    }

    // ── Build data rows grouped by type ───────────────────────────────────
    List<pw.Widget> buildRows() {
      final rows = <pw.Widget>[];
      String? lastType;
      int idx = 0;

      for (final item in sorted) {
        final type = (item['type'] ?? '').toString();
        final name = (item['name'] ?? '').toString();
        final barcode = MasterProformaService.displayBarcode((item['barcode'] ?? item['code'] ?? '—').toString(), type); // TAB-001
        final dose = (item['dose'] ?? '').toString();
        final qty     = (item['quantity'] as int?) ?? 0;
        final low     = qty < 10;

        // Group header when type changes
        if (type != lastType) {
          lastType = type;
          rows.add(typeHeader(type));
        }

        idx++;
        // Alternating row shade (very light grey for even rows, nothing for odd)
        final rowBg = idx % 2 == 0 ? GmwfPdfColors.surface : null;

        // Name cell: medicine name only
        final nameCell = pw.Container(
          width: colName,
          height: 20,
          padding: const pw.EdgeInsets.symmetric(horizontal: 4, vertical: 2),
          decoration: _border(bg: rowBg),
          alignment: pw.Alignment.centerLeft,
          child: pw.Text(
            name,
            overflow: pw.TextOverflow.clip,
            maxLines: 1,
            style: pw.TextStyle(
                fontSize: 7.5,
                fontWeight: pw.FontWeight.bold,
                color: GmwfPdfColors.ink),
          ),
        );

        rows.add(pw.Row(children: [
          dCell('$idx', colNo,
              align: pw.Alignment.center,
              bg: rowBg,
              style: pw.TextStyle(
                  fontSize: 6.5,
                  fontWeight: pw.FontWeight.bold,
                  color: GmwfPdfColors.muted)),
          nameCell,
          dCell(barcode, colBarcode,
              align: pw.Alignment.center,
              bg: rowBg,
              style: const pw.TextStyle(fontSize: 6.5, color: GmwfPdfColors.brandMid)),
          dCell(_typeAbbrev(type), colType,
              align: pw.Alignment.center, bg: rowBg),
          dCell(dose, colDose, bg: rowBg),
          dCell(
            _fmtQty(qty),
            colQty,
            align: pw.Alignment.center,
            bg: rowBg,
            style: pw.TextStyle(
              fontSize: 7.5,
              fontWeight: low ? pw.FontWeight.bold : pw.FontWeight.normal,
              color: low ? GmwfPdfColors.danger : GmwfPdfColors.ink,
            ),
          ),
          stockBox(colPhysical, bg: rowBg),
        ]));
      }
      return rows;
    }

    // ── Summary by type ────────────────────────────────────────────────────
    pw.Widget buildSummary() {
      final Map<String, int> tCounts = {};
      final Map<String, int> tQtys   = {};
      for (final item in sorted) {
        final t   = (item['type'] ?? 'Other').toString();
        final qty = (item['quantity'] as int?) ?? 0;
        tCounts[t] = (tCounts[t] ?? 0) + 1;
        tQtys[t]   = (tQtys[t]   ?? 0) + qty;
      }
      final types = tCounts.keys.toList()
        ..sort((a, b) => _typeIdx(a).compareTo(_typeIdx(b)));

      return pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          pw.Container(
            width: double.infinity,
            padding: const pw.EdgeInsets.symmetric(horizontal: 6, vertical: 3),
            decoration: pw.BoxDecoration(
              color: GmwfPdfColors.brandSoft,
              border: pw.Border.all(color: GmwfPdfColors.brandLine, width: 0.5),
            ),
            child: pw.Text(
              'SUMMARY BY TYPE',
              style: pw.TextStyle(
                  fontSize: 8,
                  fontWeight: pw.FontWeight.bold,
                  color: GmwfPdfColors.brand),
            ),
          ),
          pw.Container(
            padding: const pw.EdgeInsets.all(8),
            decoration: pw.BoxDecoration(
              border: pw.Border(
                left:   const pw.BorderSide(color: GmwfPdfColors.border, width: 0.5),
                right:  const pw.BorderSide(color: GmwfPdfColors.border, width: 0.5),
                bottom: const pw.BorderSide(color: GmwfPdfColors.border, width: 0.5),
              ),
            ),
            child: pw.Wrap(
              spacing: 14,
              runSpacing: 4,
              children: types.map((t) {
                return pw.Text(
                  '${_typeLabel(t)}: ${tCounts[t]} formula${(tCounts[t] ?? 0) == 1 ? '' : 's'}'
                  '  |  ${_fmtQty(tQtys[t] ?? 0)} units',
                  style: const pw.TextStyle(fontSize: 7.5, color: GmwfPdfColors.text2),
                );
              }).toList()
                ..add(
                  pw.Text(
                    'Low stock (< 10 units): $lowCount medicine${lowCount == 1 ? '' : 's'}'
                    '     Total: $totalMed medicines  |  ${_fmtQty(totalQty)} units',
                    style: pw.TextStyle(
                        fontSize: 7.5,
                        fontWeight: pw.FontWeight.bold,
                        color: GmwfPdfColors.ink),
                  ),
                ),
            ),
          ),
        ],
      );
    }

    // ── Sign-off row ──────────────────────────────────────────────────────
    pw.Widget buildSignatures() {
      pw.Widget sigBox(String label) => pw.Expanded(
            child: pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.center,
              children: [
                pw.Container(
                  height: 30,
                  margin: const pw.EdgeInsets.symmetric(horizontal: 6),
                  decoration: const pw.BoxDecoration(
                    border: pw.Border(
                      bottom: pw.BorderSide(
                          color: GmwfPdfColors.ink, width: 0.7),
                    ),
                  ),
                ),
                pw.SizedBox(height: 3),
                pw.Text(label,
                    textAlign: pw.TextAlign.center,
                    style: const pw.TextStyle(
                        fontSize: 6.5, color: GmwfPdfColors.text2)),
              ],
            ),
          );

      return pw.Container(
        padding: const pw.EdgeInsets.symmetric(horizontal: 4, vertical: 8),
        decoration: pw.BoxDecoration(
          border: pw.Border.all(color: GmwfPdfColors.border, width: 0.5),
        ),
        child: pw.Column(children: [
          pw.Text('VERIFICATION & SIGN-OFF',
              style: pw.TextStyle(
                  fontSize: 7,
                  fontWeight: pw.FontWeight.bold,
                  color: GmwfPdfColors.brand)),
          pw.SizedBox(height: 8),
          pw.Row(children: [
            sigBox('Counted By'),
            sigBox('Verified By'),
            sigBox('Date of Count'),
            sigBox('Remarks'),
          ]),
        ]),
      );
    }

    // ── Assemble PDF ──────────────────────────────────────────────────────
    final pdf = pw.Document(theme: fonts.theme);

    pdf.addPage(pw.MultiPage(
      pageFormat: PdfPageFormat.a4.copyWith(
        marginTop: 16, marginBottom: 16,
        marginLeft: 16, marginRight: 16,
      ),

      // ── Header (repeats every page) ────────────────────────────────────
      header: (ctx) => pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          pw.Row(
            crossAxisAlignment: pw.CrossAxisAlignment.center,
            children: [
              if (logo != null)
                pw.Container(
                  width: 46,
                  height: 46,
                  margin: const pw.EdgeInsets.only(right: 10),
                  child: pw.Image(logo, fit: pw.BoxFit.contain),
                ),
              pw.Expanded(
                child: pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.start,
                  children: [
                    pw.Text(
                      'Gulzar Madina Welfare Foundation',
                      style: pw.TextStyle(
                          fontSize: 12,
                          fontWeight: pw.FontWeight.bold,
                          color: GmwfPdfColors.brand),
                    ),
                    pw.SizedBox(height: 1),
                    pw.Text(
                      'INVENTORY STOCK CHECKLIST - $branchName',
                      style: pw.TextStyle(
                          fontSize: 9,
                          fontWeight: pw.FontWeight.bold,
                          color: GmwfPdfColors.ink),
                    ),
                    pw.Text(
                      'Generated: $dateStr  $timeStr'
                      '     Formulas: $totalMed'
                      '     Total Units: ${_fmtQty(totalQty)}',
                      style: const pw.TextStyle(
                          fontSize: 7, color: GmwfPdfColors.text2),
                    ),
                  ],
                ),
              ),
              // Instructions
              pw.Container(
                padding: const pw.EdgeInsets.symmetric(
                    horizontal: 8, vertical: 5),
                decoration: pw.BoxDecoration(
                  color: GmwfPdfColors.accentSoft,
                  border: pw.Border.all(
                      color: GmwfPdfColors.accentLine, width: 0.6),
                ),
                child: pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.start,
                  children: [
                    pw.Text('HOW TO USE',
                        style: pw.TextStyle(
                            fontSize: 6,
                            fontWeight: pw.FontWeight.bold,
                            color: GmwfPdfColors.accentStrong)),
                    pw.SizedBox(height: 2),
                    pw.Text('1. Count physical stock',
                        style: const pw.TextStyle(
                            fontSize: 6, color: GmwfPdfColors.text2)),
                    pw.Text('2. Write in last column',
                        style: const pw.TextStyle(
                            fontSize: 6, color: GmwfPdfColors.text2)),
                    pw.Text('3. Compare with Sys. Qty',
                        style: const pw.TextStyle(
                            fontSize: 6, color: GmwfPdfColors.text2)),
                  ],
                ),
              ),
            ],
          ),
          pw.SizedBox(height: 5),
          GmwfPdf.goldRule(height: 1.2),
          pw.SizedBox(height: 4),
          // Column header row
          pw.Row(children: [
            hCell('#',               colNo,       align: pw.Alignment.center),
            hCell('Medicine Name',    colName),
            hCell('Barcode',         colBarcode,  align: pw.Alignment.center),
            hCell('Type',            colType,     align: pw.Alignment.center),
            hCell('Dose',            colDose),
            hCell('Sys. Qty',        colQty,      align: pw.Alignment.center),
            hCell('Physical Stock',  colPhysical, align: pw.Alignment.center),
          ]),
        ],
      ),

      // ── Footer ────────────────────────────────────────────────────────
      footer: (ctx) => pw.Column(children: [
        pw.Divider(thickness: 0.5, color: GmwfPdfColors.border),
        pw.Row(
          mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
          children: [
            pw.Text(
              'GMWF Inventory Checklist - $branchName - $dateStr',
              style: const pw.TextStyle(
                  fontSize: 6, color: GmwfPdfColors.muted),
            ),
            pw.Text(
              'Page ${ctx.pageNumber} / ${ctx.pagesCount}',
              style: const pw.TextStyle(
                  fontSize: 6, color: GmwfPdfColors.muted),
            ),
          ],
        ),
      ]),

      // ── Body ──────────────────────────────────────────────────────────
      build: (ctx) => [
        ...buildRows(),
        pw.SizedBox(height: 18),
        buildSummary(),
        pw.SizedBox(height: 12),
        buildSignatures(),
      ],
    ));

    return pdf.save();
  }
}
