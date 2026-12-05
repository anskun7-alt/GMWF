import 'dart:io';
import 'package:gmwf/design/tokens/soft_palette.dart';
import 'package:gmwf/design/tokens/comfort_colors.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:gmwf/design/components/app_toast.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:http/http.dart' as http;
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:excel/excel.dart' hide Border, BorderStyle;
import 'package:excel/excel.dart' as exc;
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import 'package:arabic_reshaper/arabic_reshaper.dart';
import '../../../services/pdf/gmwf_pdf_theme.dart';
import '../models/madrassa_config.dart';
import '../models/madrassa_fee_logic.dart';
import '../models/madrassa_hifz_progress.dart';
import 'madrassa_local_storage.dart';
import '../../../constants/navigator_key.dart';

class MadrassaReportHelper {
  static pw.Font? _amiriFont;

  /// Safely converts whatever Map-ish value comes back from Firestore /
  /// JSON / local-storage into a proper `Map<String, dynamic>`. Firestore
  /// (and some local/json sources) can hand back a raw `Map<dynamic,
  /// dynamic>` for nested maps, and a direct `as Map<String, dynamic>`
  /// cast on that throws:
  ///   "type '_Map<dynamic, dynamic>' is not a subtype of type
  ///    'Map<String, dynamic>?' in type cast"
  /// `Map<String, dynamic>.from(...)` re-keys everything as Strings (via
  /// toString() on each key) instead of doing an unsafe runtime cast, so
  /// this never throws for a Map of any shape.
  static Map<String, dynamic>? _asStringMap(dynamic raw) {
    if (raw == null) return null;
    if (raw is Map<String, dynamic>) return raw;
    if (raw is Map) return Map<String, dynamic>.from(raw);
    return null;
  }

  static Map<String, dynamic> getAcademicProgress({
    required String studentId,
    required List<dynamic> logs,
  }) {
    final sortedLogs = [...logs]..sort((a, b) {
      final aId = a is DocumentSnapshot ? a.id : (a as Map)['id']?.toString() ?? '';
      final bId = b is DocumentSnapshot ? b.id : (b as Map)['id']?.toString() ?? '';
      return aId.compareTo(bId);
    });
    int firstLines = -1;
    int lastLines = -1;
    int monthNewLines = 0;
    int latestSabkiPara = 0;
    String latestSabkiRatio = '';
    int latestManzilPara = 0;
    String latestManzilRatio = '';

    for (var logDoc in sortedLogs) {
      Map<String, dynamic>? logData;
      if (logDoc is DocumentSnapshot) {
        logData = _asStringMap(logDoc.data());
      } else if (logDoc is Map) {
        logData = Map<String, dynamic>.from(logDoc);
      }
      if (logData == null || !logData.containsKey(studentId)) continue;
      final studentLog = _asStringMap(logData[studentId]);
      if (studentLog == null) continue;

      final currentLines = (studentLog['currentLines'] as num?)?.toInt() ?? int.tryParse(studentLog['currentLines']?.toString() ?? '');
      if (currentLines != null && currentLines > 0) {
        if (firstLines == -1) firstLines = currentLines;
        lastLines = currentLines;
      }
      // The month's lines = the sum of each day's NEW lines (MadrassaHifzProgress.dayLines).
      // last − first of the running counter went wrong whenever the counter restarted.
      final dayIso = (logData['dateKey'] ??
              (logDoc is DocumentSnapshot ? logDoc.id : logData['id']) ??
              '')
          .toString();
      monthNewLines += MadrassaHifzProgress.dayLines(MadrassaHifzProgress.dayOfLogKey(dayIso), studentLog);

      final sabkiPara = (studentLog['sabkiPara'] as num?)?.toInt() ?? int.tryParse(studentLog['sabkiPara']?.toString() ?? '');
      final sabkiRatio = studentLog['sabkiRatio']?.toString();
      if (sabkiPara != null && sabkiPara > 0) {
        latestSabkiPara = sabkiPara;
        latestSabkiRatio = sabkiRatio ?? '';
      } else if (sabkiRatio == 'nahi_sunaya') {
        latestSabkiPara = 0;
        latestSabkiRatio = 'nahi_sunaya';
      }

      final manzilPara = (studentLog['manzilPara'] as num?)?.toInt() ?? int.tryParse(studentLog['manzilPara']?.toString() ?? '');
      final manzilRatio = studentLog['manzilRatio']?.toString();
      if (manzilPara != null && manzilPara > 0) {
        latestManzilPara = manzilPara;
        latestManzilRatio = manzilRatio ?? '';
      } else if (manzilRatio == 'nahi_sunaya') {
        latestManzilPara = 0;
        latestManzilRatio = 'nahi_sunaya';
      }
    }

    final int linesMemorized = monthNewLines;

    return {
      'linesMemorized': linesMemorized,
      'lastLines': lastLines == -1 ? 0 : lastLines,
      'sabkiPara': latestSabkiPara,
      'sabkiRatio': latestSabkiRatio,
      'manzilPara': latestManzilPara,
      'manzilRatio': latestManzilRatio,
    };
  }

  /// Walks a student's logs for the period and pulls out the actual *dates*
  /// (not just counts) of absence, leave, days the uniform wasn't proper,
  /// and days a message wasn't replied to — used by the Excel export's
  /// "Attendance & Compliance Details" rows.
  ///
  /// IMPORTANT — field-name assumption: each log document's id is assumed to
  /// be (or start with) a parseable date, e.g. "2026-06-15", which is how
  /// `getAcademicProgress` above already sorts logs. Per-student status is
  /// read from `studentLog['status']` (expected values: 'present', 'absent',
  /// 'leave') with a fallback to legacy boolean fields `absent`/`leave` if
  /// `status` isn't present.
  ///
  /// Uniform / message-reply field names are NOT fully confirmed against
  /// your live schema, so this checks a handful of common variants for each
  /// (in priority order) instead of a single hardcoded key.
  static Map<String, List<String>> getAttendanceDetails({
    required String studentId,
    required List<dynamic> logs,
  }) {
    final sortedLogs = [...logs]..sort((a, b) {
      final aId = a is DocumentSnapshot ? a.id : (a as Map)['id']?.toString() ?? '';
      final bId = b is DocumentSnapshot ? b.id : (b as Map)['id']?.toString() ?? '';
      return aId.compareTo(bId);
    });

    final absentDates = <String>[];
    final leaveDates = <String>[];
    final uniformNotProperDates = <String>[];
    final messageNotRepliedDates = <String>[];

    // Candidate field names, checked in order, for uniform compliance and
    // message-reply status. The first key present on the log entry wins.
    const uniformKeys = ['uniform', 'uniformProper', 'uniformOk', 'isUniformProper'];
    const messageKeys = ['message', 'messageReplied', 'msgReplied', 'reply', 'replied'];

    /// Reads a boolean-ish value out of a log map, trying several possible
    /// keys and several possible value encodings (bool, "yes"/"no",
    /// "true"/"false", 1/0). Returns null if no candidate key is present at
    /// all (so "not recorded" can be distinguished from "recorded as false").
    bool? readBoolField(Map<String, dynamic> studentLog, List<String> keys) {
      for (final key in keys) {
        if (!studentLog.containsKey(key)) continue;
        final raw = studentLog[key];
        if (raw is bool) return raw;
        if (raw is num) return raw != 0;
        if (raw is String) {
          final v = raw.trim().toLowerCase();
          if (v == 'true' || v == 'yes' || v == '1') return true;
          if (v == 'false' || v == 'no' || v == '0') return false;
        }
      }
      return null;
    }

    String formatLogDate(String rawId) {
      // Log ids are typically date-stamped (e.g. "2026-06-15"); fall back to
      // the raw id if it doesn't parse so nothing silently disappears.
      final parsed = DateTime.tryParse(rawId);
      if (parsed != null) return DateFormat('dd MMM').format(parsed);
      return rawId;
    }

    for (var logDoc in sortedLogs) {
      String logId;
      Map<String, dynamic>? logData;
      if (logDoc is DocumentSnapshot) {
        logId = logDoc.id;
        logData = _asStringMap(logDoc.data());
      } else if (logDoc is Map) {
        logId = (logDoc['id'] ?? '').toString();
        logData = Map<String, dynamic>.from(logDoc);
      } else {
        continue;
      }
      if (logData == null || !logData.containsKey(studentId)) continue;
      final studentLog = _asStringMap(logData[studentId]);
      if (studentLog == null) continue;

      final dateLabel = formatLogDate(logId);

      // ── Attendance status ──────────────────────────────────────────
      final status = studentLog['status']?.toString().toLowerCase();
      final isAbsent = status == 'absent' || studentLog['absent'] == true;
      final isLeave = status == 'leave' || studentLog['leave'] == true;
      if (isAbsent) absentDates.add(dateLabel);
      if (isLeave) leaveDates.add(dateLabel);

      // ── Uniform ─────────────────────────────────────────────────────
      // Flagged as "not proper" only when explicitly recorded as false, so
      // missing/unrecorded data isn't flagged as non-compliant by default.
      final uniformOk = readBoolField(studentLog, uniformKeys);
      if (uniformOk == false) {
        uniformNotProperDates.add(dateLabel);
      }

      // ── Message reply ──────────────────────────────────────────────
      final messageReplied = readBoolField(studentLog, messageKeys);
      if (messageReplied == false) {
        messageNotRepliedDates.add(dateLabel);
      }
    }

    return {
      'absent': absentDates,
      'leave': leaveDates,
      'uniformNotProper': uniformNotProperDates,
      'messageNotReplied': messageNotRepliedDates,
    };
  }

  static Future<void> exportMonthlyPdf({
    required MadrassaConfig config,
    required List<dynamic> students,
    required List<dynamic> logs,
    List<DateTime> holidays = const [],
  }) async {
    // GMWF PDF theme (user, 2026-12-03): Inter + Amiri, emerald / gold, stone neutrals.
    final fonts = await GmwfPdfFonts.load();
    final pdf = pw.Document(theme: fonts.theme);

    final monthName = DateFormat('MMMM yyyy').format(DateTime(config.year, config.month));
    final workingDays = MadrassaFeeLogic.getWorkingDaysCount(config.year, config.month, holidays);

    final logoData = await rootBundle.load('assets/logo/gmwf-1.webp');
    final logoImage = pw.MemoryImage(logoData.buffer.asUint8List());

    String formatRatioCompact(String ratio) {
      if (ratio == '1/4') return '1/4';
      if (ratio == '1/2') return '1/2';
      if (ratio == '3/4') return '3/4';
      if (ratio == '1') return '1';
      if (ratio == 'nahi_sunaya') return 'NS';
      return ratio;
    }

    // ── Pre-compute every row's data once so we can both render the table
    // AND build an accurate grand-totals row at the bottom. ───────────────
    final rows = <Map<String, dynamic>>[];
    double totalSavings = 0, totalDue = 0;
    int totalPresent = 0, totalLeave = 0, totalAbsent = 0;

    for (final s in students) {
      final sData = s is DocumentSnapshot ? (_asStringMap(s.data()) ?? <String, dynamic>{}) : Map<String, dynamic>.from(s as Map);
      final sId = s is DocumentSnapshot ? s.id : s['id'].toString();
      final fee = MadrassaFeeLogic.calculateStudentFee(
        studentId: sId,
        studentData: sData,
        logs: logs,
        config: config,
        totalWorkingDays: workingDays,
        holidays: holidays,
      );
      final acad = getAcademicProgress(studentId: sId, logs: logs);
      final branchId = (sData['branchId']?.toString() ?? config.id).toLowerCase().trim();
      final pRec = MadrassaLocalStorage.getFeePaymentCached(branchId, config.year, config.month, sId);
      final pState = MadrassaFeeLogic.paymentState((fee['amountDue'] as num).toDouble(), pRec);
      // What is still to collect (today's fee − paid − concession; paid months are 0).
      final due = pState.balanceDue;
      final pStatus = pState.isPaid ? 'paid' : (pState.isPartial ? 'partial' : 'unpaid');
      final pPaid = pState.amountPaid;

      totalSavings += (fee['totalSavings'] as num).toDouble();
      totalDue += due;
      totalPresent += (fee['present'] as num).toInt();
      totalLeave += (fee['leave'] as num).toInt();
      totalAbsent += (fee['absent'] as num).toInt();

      rows.add({
        'name': sData['name'] ?? '',
        'rollNumber': sData['rollNumber'] ?? '',
        'fee': fee,
        'acad': acad,
        'isPaid': pStatus == 'paid',
        'status': pStatus,
        'amountPaid': pPaid,
      });
    }

    // ── Layout on the GMWF PDF theme (user, 2026-12-03) ─────────────────────
    final isFeeEnabled = config.enableFees;
    final now = DateTime.now();
    final isCurrentMonth = config.year == now.year && config.month == now.month;
    final countedDays = rows.isEmpty
        ? workingDays
        : rows.map((r) => ((r['fee'] as Map)['workingDays'] as num?)?.toInt() ?? 0).fold<int>(0, (a, b) => a > b ? a : b);
    final unpaidCount = rows.where((r) => r['isPaid'] != true && ((r['fee'] as Map)['amountDue'] as num) > 0.5).length;
    final hasUrdu = RegExp(r'[؀-ۿݐ-ݿﭐ-﷿ﹰ-﻿]');

    String rs(num v) => NumberFormat('#,##0').format(v.round());
    String ptmText(Map fee) {
      if (fee['ptm'] == true) return 'Yes';
      if (fee['ptmNotHeld'] == true) return 'Not held';
      if (fee['ptmNotYet'] == true) return 'Not yet';
      if (((fee['ptmSavings'] as num?) ?? 0) > 0) return 'n/a';
      return 'Missed';
    }

    pw.Widget headCell(String t, {pw.Alignment align = pw.Alignment.center}) => pw.Container(
          alignment: align,
          padding: const pw.EdgeInsets.symmetric(horizontal: 4, vertical: 6),
          child: pw.Text(t, style: fonts.style(7.5, b: true, color: GmwfPdfColors.brandStrong), textAlign: pw.TextAlign.center),
        );
    pw.Widget cell(String t, {PdfColor color = GmwfPdfColors.ink, bool bold = false, pw.Alignment align = pw.Alignment.center}) =>
        pw.Container(
          alignment: align,
          padding: const pw.EdgeInsets.symmetric(horizontal: 4, vertical: 4.5),
          child: pw.Text(t, style: fonts.style(8, b: bold, color: color)),
        );
    pw.Widget nameCell(String name) => pw.Container(
          alignment: pw.Alignment.centerLeft,
          padding: const pw.EdgeInsets.symmetric(horizontal: 5, vertical: 3),
          child: hasUrdu.hasMatch(name)
              ? fonts.urdu(name, size: 10, align: pw.TextAlign.left)
              : pw.Text(name, style: fonts.style(8.5, semi: true)),
        );
    pw.Widget kpi(String label, String value, {PdfColor color = GmwfPdfColors.ink}) => pw.Expanded(
          child: pw.Container(
            padding: const pw.EdgeInsets.symmetric(horizontal: 10, vertical: 7),
            decoration: pw.BoxDecoration(
              color: GmwfPdfColors.white,
              border: pw.Border.all(color: GmwfPdfColors.border, width: 0.6),
              borderRadius: pw.BorderRadius.circular(6),
            ),
            child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
              pw.Text(label, style: fonts.style(7, semi: true, color: GmwfPdfColors.muted)),
              pw.SizedBox(height: 2),
              pw.Text(value, style: fonts.style(12.5, b: true, color: color)),
            ]),
          ),
        );

    final headers = <String>[
      '#', 'Student', 'Roll', 'Days', 'P', 'L', 'A', 'Uniform', 'Reply', 'PTM',
      'Sabak', 'Sabki', 'Manzil',
      if (isFeeEnabled) ...['Saved Rs', 'Fee Rs', 'Status'],
    ];
    final widths = <int, pw.TableColumnWidth>{
      0: const pw.FixedColumnWidth(20),
      1: const pw.FlexColumnWidth(3.2),
      2: const pw.FixedColumnWidth(30),
      3: const pw.FixedColumnWidth(30),
      4: const pw.FixedColumnWidth(24),
      5: const pw.FixedColumnWidth(24),
      6: const pw.FixedColumnWidth(24),
      7: const pw.FixedColumnWidth(44),
      8: const pw.FixedColumnWidth(40),
      9: const pw.FixedColumnWidth(42),
      10: const pw.FixedColumnWidth(54),
      11: const pw.FixedColumnWidth(44),
      12: const pw.FixedColumnWidth(44),
      if (isFeeEnabled) ...{
        13: const pw.FixedColumnWidth(50),
        14: const pw.FixedColumnWidth(50),
        15: const pw.FixedColumnWidth(54),
      },
    };

    final tableRows = <pw.TableRow>[
      pw.TableRow(
        decoration: const pw.BoxDecoration(color: GmwfPdfColors.brandSoft),
        repeat: true,
        children: [
          for (var i = 0; i < headers.length; i++)
            headCell(headers[i], align: i == 1 ? pw.Alignment.centerLeft : pw.Alignment.center),
        ],
      ),
    ];
    for (var i = 0; i < rows.length; i++) {
      final row = rows[i];
      final fee = row['fee'] as Map<String, dynamic>;
      final acad = row['acad'] as Map<String, dynamic>;
      final days = fee['activeWorkingDays'];
      final linesMemorized = acad['linesMemorized'] as int;
      final cumulativeLines = acad['lastLines'] as int;
      final sabkiPara = acad['sabkiPara'] as int;
      final sabkiRatio = acad['sabkiRatio'] as String;
      final manzilPara = acad['manzilPara'] as int;
      final manzilRatio = acad['manzilRatio'] as String;
      final sabakText = linesMemorized > 0
          ? '+$linesMemorized ($cumulativeLines)'
          : (cumulativeLines > 0 ? '($cumulativeLines)' : '-');
      final sabkiText = sabkiPara > 0
          ? '$sabkiPara (${formatRatioCompact(sabkiRatio)})'
          : (sabkiRatio == 'nahi_sunaya' ? 'NS' : '-');
      final manzilText = manzilPara > 0
          ? '$manzilPara (${formatRatioCompact(manzilRatio)})'
          : (manzilRatio == 'nahi_sunaya' ? 'NS' : '-');
      final due = (fee['amountDue'] as num).toDouble();
      final paid = row['isPaid'] == true;
      final status = paid
          ? 'Paid'
          : (due <= 0.5 ? 'Nothing due' : (row['status'] == 'partial' ? 'Part paid' : 'Unpaid'));
      final statusColor = paid || due <= 0.5
          ? GmwfPdfColors.success
          : (row['status'] == 'partial' ? GmwfPdfColors.warning : GmwfPdfColors.danger);
      final absent = (fee['absent'] as num).toInt();
      final ptm = ptmText(fee);

      tableRows.add(pw.TableRow(
        decoration: pw.BoxDecoration(color: i.isOdd ? GmwfPdfColors.surface : GmwfPdfColors.white),
        verticalAlignment: pw.TableCellVerticalAlignment.middle,
        children: [
          cell('${i + 1}', color: GmwfPdfColors.muted),
          nameCell('${row['name'] ?? ''}'),
          cell('${row['rollNumber'] ?? ''}', color: GmwfPdfColors.text2),
          cell('$days'),
          cell('${fee['present']}', color: GmwfPdfColors.success, bold: true),
          cell('${fee['leave']}', color: GmwfPdfColors.warning),
          cell('$absent', color: absent > 0 ? GmwfPdfColors.danger : GmwfPdfColors.muted, bold: absent > 0),
          cell('${fee['uniform']}/$days'),
          cell('${fee['message']}/$days'),
          cell(ptm, color: ptm == 'Missed' ? GmwfPdfColors.danger : GmwfPdfColors.text2),
          cell(sabakText, color: GmwfPdfColors.text2),
          cell(sabkiText, color: GmwfPdfColors.text2),
          cell(manzilText, color: GmwfPdfColors.text2),
          if (isFeeEnabled) ...[
            cell(rs(fee['totalSavings'] as num), color: GmwfPdfColors.brandMid),
            cell(rs(due), bold: true, color: due > 0.5 ? GmwfPdfColors.danger : GmwfPdfColors.success),
            cell(status, bold: true, color: statusColor),
          ],
        ],
      ));
    }

    pdf.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4.landscape,
        margin: const pw.EdgeInsets.fromLTRB(24, 20, 24, 18),
        header: (pw.Context context) => pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.stretch,
          children: [
            pw.Container(
              padding: const pw.EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: const pw.BoxDecoration(
                color: GmwfPdfColors.brand,
                borderRadius: pw.BorderRadius.vertical(top: pw.Radius.circular(6)),
              ),
              child: pw.Row(children: [
                pw.ClipOval(
                  child: pw.Container(
                    color: GmwfPdfColors.white,
                    width: 34,
                    height: 34,
                    padding: const pw.EdgeInsets.all(2),
                    child: pw.Image(logoImage, fit: pw.BoxFit.contain),
                  ),
                ),
                pw.SizedBox(width: 10),
                pw.Expanded(
                  child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
                    pw.Text('GULZAR MADINA WELFARE  ·  MADRASSA', style: fonts.style(7.5, semi: true, color: GmwfPdfColors.brandOnDark)),
                    pw.SizedBox(height: 2),
                    pw.Text('Monthly report  ·  $monthName', style: fonts.style(15, b: true, color: GmwfPdfColors.white)),
                  ]),
                ),
                pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.end, children: [
                  pw.Text('$countedDays working days counted', style: fonts.style(8.5, semi: true, color: GmwfPdfColors.white)),
                  if (isCurrentMonth)
                    pw.Text('Up to ${DateFormat('dd MMM yyyy').format(now)} (month not over)',
                        style: fonts.style(7.5, color: GmwfPdfColors.brandOnDark)),
                ]),
              ]),
            ),
            GmwfPdf.goldRule(),
            pw.SizedBox(height: 10),
          ],
        ),
        footer: (pw.Context context) => pw.Container(
          padding: const pw.EdgeInsets.only(top: 6),
          decoration: const pw.BoxDecoration(border: pw.Border(top: pw.BorderSide(color: GmwfPdfColors.border, width: 0.5))),
          child: pw.Row(mainAxisAlignment: pw.MainAxisAlignment.spaceBetween, children: [
            pw.Text('Gulzar Madina Welfare  ·  Madrassa monthly report', style: fonts.style(7, color: GmwfPdfColors.muted)),
            pw.Text('Printed ${DateFormat('dd MMM yyyy, h:mm a').format(now)}  ·  Page ${context.pageNumber} of ${context.pagesCount}',
                style: fonts.style(7, color: GmwfPdfColors.muted)),
          ]),
        ),
        build: (pw.Context context) => [
          pw.Row(children: [
            kpi('Students', '${rows.length}'),
            pw.SizedBox(width: 6),
            kpi('Present (days)', '$totalPresent', color: GmwfPdfColors.success),
            pw.SizedBox(width: 6),
            kpi('Leave (days)', '$totalLeave', color: GmwfPdfColors.warning),
            pw.SizedBox(width: 6),
            kpi('Absent (days)', '$totalAbsent', color: totalAbsent > 0 ? GmwfPdfColors.danger : GmwfPdfColors.ink),
            if (isFeeEnabled) ...[
              pw.SizedBox(width: 6),
              kpi('Savings given', 'Rs ${rs(totalSavings)}', color: GmwfPdfColors.brandMid),
              pw.SizedBox(width: 6),
              kpi('Still to collect', 'Rs ${rs(totalDue)}', color: totalDue > 0.5 ? GmwfPdfColors.danger : GmwfPdfColors.success),
              pw.SizedBox(width: 6),
              kpi('Students with dues', '$unpaidCount', color: unpaidCount > 0 ? GmwfPdfColors.danger : GmwfPdfColors.success),
            ],
          ]),
          pw.SizedBox(height: 10),
          pw.Table(
            columnWidths: widths,
            border: const pw.TableBorder(
              horizontalInside: pw.BorderSide(color: GmwfPdfColors.border, width: 0.4),
              top: pw.BorderSide(color: GmwfPdfColors.brandLine, width: 0.8),
              bottom: pw.BorderSide(color: GmwfPdfColors.brandLine, width: 0.8),
            ),
            children: tableRows,
          ),
          if (isFeeEnabled) ...[
            pw.SizedBox(height: 8),
            pw.Container(
              padding: const pw.EdgeInsets.symmetric(horizontal: 10, vertical: 7),
              decoration: pw.BoxDecoration(
                color: GmwfPdfColors.accentSoft,
                border: pw.Border.all(color: GmwfPdfColors.accentLine, width: 0.6),
                borderRadius: pw.BorderRadius.circular(6),
              ),
              child: pw.Text(
                'How the fee is counted: base fee Rs ${rs(config.baseFee)}; savings up to Rs ${rs(config.attendanceMaxDeduction)} attendance, '
                'Rs ${rs(config.uniformMaxDeduction)} uniform, Rs ${rs(config.messageTotalDeduction)} message reply and Rs ${rs(config.ptmDeduction)} PTM, '
                'shared over the working days. Sundays, holidays and days the madrassa was closed are not counted, and nothing is asked of a '
                'student on approved leave (it counts as present, clean uniform and replied). A reply sent on Sunday counts for Saturday.',
                style: fonts.style(7.5, color: GmwfPdfColors.accentStrong),
              ),
            ),
          ],
        ],
      ),
    );


    final bytes = await pdf.save();
    await _saveAndNotify('Madrassa_Monthly_Report_${monthName.replaceAll(' ', '_')}.pdf', bytes);
  }

  static pw.Widget _totalChip(String label, String value, {bool emphasize = false}) {
    return pw.Column(
      crossAxisAlignment: pw.CrossAxisAlignment.center,
      children: [
        pw.Text(label.toUpperCase(),
            style: pw.TextStyle(fontSize: 7, fontWeight: pw.FontWeight.bold, color: const PdfColor.fromInt(0xFF0F766E))),
        pw.SizedBox(height: 2),
        pw.Text(
          value,
          style: pw.TextStyle(
            fontSize: emphasize ? 13 : 10,
            fontWeight: pw.FontWeight.bold,
            color: emphasize ? const PdfColor.fromInt(0xFFD32F2F) : const PdfColor.fromInt(0xFF004D40),
          ),
        ),
      ],
    );
  }

  static Future<void> exportMonthlyExcel({
    required MadrassaConfig config,
    required List<dynamic> students,
    required List<dynamic> logs,
    List<DateTime> holidays = const [],
  }) async {
    final excel = Excel.createExcel();
    final String sheetName = 'Monthly Report';
    excel.rename('Sheet1', sheetName);
    final Sheet sheet = excel[sheetName];
    excel.setDefaultSheet(sheetName);
    
    final monthName = DateFormat('MMMM yyyy').format(DateTime(config.year, config.month));
    final workingDays = MadrassaFeeLogic.getWorkingDaysCount(config.year, config.month, holidays);

    // Styling
    final headerStyle = CellStyle(
      bold: true,
      backgroundColorHex: ExcelColor.fromHexString('#008080'), // Teal
      fontColorHex: ExcelColor.fromHexString('#FFFFFF'),
      horizontalAlign: HorizontalAlign.Center,
      verticalAlign: VerticalAlign.Center,
      topBorder: exc.Border(borderStyle: exc.BorderStyle.Thin),
      bottomBorder: exc.Border(borderStyle: exc.BorderStyle.Thin),
      leftBorder: exc.Border(borderStyle: exc.BorderStyle.Thin),
      rightBorder: exc.Border(borderStyle: exc.BorderStyle.Thin),
    );

    final titleStyle = CellStyle(
      bold: true,
      fontSize: 14,
      fontColorHex: ExcelColor.fromHexString('#004D40'), // Deep Teal
    );

    // Set Column Widths
    sheet.setColumnWidth(0, 5); // #
    sheet.setColumnWidth(1, 25); // Student Name
    sheet.setColumnWidth(2, 15); // Roll
    for (int c = 3; c <= 19; c++) {
      sheet.setColumnWidth(c, 12);
    }

    // Headers & Branding
    try {
      final ByteData data = await rootBundle.load('assets/logo/gmwf-1.webp');
      final Uint8List imageBytes = data.buffer.asUint8List();
      (excel as dynamic).insertImage(sheetName, imageBytes, 0, 0);
    } catch (e) {
      debugPrint("Excel Logo Error: $e");
    }

    // Main Title with Merged Cells
    var titleCell = sheet.cell(CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: 0));
    titleCell.value = TextCellValue('Gulzar Madina Welfare Foundation');
    titleCell.cellStyle = CellStyle(
      bold: true,
      fontSize: 16,
      horizontalAlign: HorizontalAlign.Left,
      fontColorHex: ExcelColor.fromHexString('#008080'), // Teal
      backgroundColorHex: ExcelColor.fromHexString('#E0F2F1'), // Light Teal
    );
    sheet.merge(CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: 0), CellIndex.indexByColumnRow(columnIndex: 5, rowIndex: 1));
    
    sheet.cell(CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: 2)).value = TextCellValue('Monthly Academic Report — $monthName');
    sheet.cell(CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: 2)).cellStyle = CellStyle(italic: true, horizontalAlign: HorizontalAlign.Left);
    sheet.merge(CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: 2), CellIndex.indexByColumnRow(columnIndex: 5, rowIndex: 2));

    if (config.year == DateTime.now().year && config.month == DateTime.now().month) {
      var statusCell = sheet.cell(CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: 3));
      statusCell.value = TextCellValue('Report Status: Data compiled till today (${DateFormat('yyyy-MM-dd').format(DateTime.now())})');
      statusCell.cellStyle = CellStyle(italic: true, horizontalAlign: HorizontalAlign.Left, fontColorHex: ExcelColor.fromHexString('#C62828'));
      sheet.merge(CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: 3), CellIndex.indexByColumnRow(columnIndex: 5, rowIndex: 3));
    }

    const int headerRow = 4;
    final bool isFeeEnabled = config.enableFees;
    final headers = [
      '#', 'Student Name', 'Roll Number', 'Total Days', 'Present', 'Leave', 'Absent',
      'Uniform Days',
      'Sabak (Lines)', 'Cumulative Lines', 'Latest Sabki Para', 'Latest Sabki Ratio',
      'Latest Manzil Para', 'Latest Manzil Ratio',
      if (isFeeEnabled) 'Att. Savings',
      if (isFeeEnabled) 'Uni. Savings',
      'Msg Replied',
      'PTM Joined',
      if (isFeeEnabled) 'Total Savings',
      if (isFeeEnabled) 'Amount Due',
    ];
    
    for (int i = 0; i < headers.length; i++) {
      var cell = sheet.cell(CellIndex.indexByColumnRow(columnIndex: i, rowIndex: headerRow));
      cell.value = TextCellValue(headers[i]);
      cell.cellStyle = headerStyle;
    }

    double totalAmountDue = 0;
    int totalStudents = students.length;

    String formatRatio(String ratio) {
      if (ratio == '1/4') return 'Pao (1/4)';
      if (ratio == '1/2') return 'Nisf (1/2)';
      if (ratio == '3/4') return 'Salasa (3/4)';
      if (ratio == '1') return 'Para (1)';
      if (ratio == 'nahi_sunaya') return 'Nahi Sunaya';
      return ratio;
    }

    for (var i = 0; i < students.length; i++) {
      final s = students[i];
      final sData = s is DocumentSnapshot ? (_asStringMap(s.data()) ?? <String, dynamic>{}) : Map<String, dynamic>.from(s as Map);
      final sId = s is DocumentSnapshot ? s.id : s['id'].toString();
      final fee = MadrassaFeeLogic.calculateStudentFee(
        studentId: sId,
        studentData: sData,
        logs: logs,
        config: config,
        totalWorkingDays: workingDays,
        holidays: holidays,
      );
      final amountDue = (fee['amountDue'] as num).toDouble();
      totalAmountDue += amountDue;

      final acad = getAcademicProgress(studentId: sId, logs: logs);
      final linesMemorized = acad['linesMemorized'] as int;
      final cumulativeLines = acad['lastLines'] as int;
      final sabkiPara = acad['sabkiPara'] as int;
      final sabkiRatio = acad['sabkiRatio'] as String;
      final manzilPara = acad['manzilPara'] as int;
      final manzilRatio = acad['manzilRatio'] as String;

      sheet.appendRow([
        IntCellValue(i + 1),
        TextCellValue('${sData['name'] ?? ''}'),
        TextCellValue('${sData['rollNumber'] ?? ''}'),
        IntCellValue(fee['activeWorkingDays']),
        IntCellValue(fee['present']),
        IntCellValue(fee['leave']),
        IntCellValue(fee['absent']),
        TextCellValue('${fee['uniform']}/${fee['activeWorkingDays']}'),
        IntCellValue(linesMemorized),
        IntCellValue(cumulativeLines),
        IntCellValue(sabkiPara),
        TextCellValue(formatRatio(sabkiRatio)),
        IntCellValue(manzilPara),
        TextCellValue(formatRatio(manzilRatio)),
        if (isFeeEnabled) DoubleCellValue((fee['attSavings'] as num).toDouble().roundToDouble()),
        if (isFeeEnabled) DoubleCellValue((fee['uniSavings'] as num).toDouble().roundToDouble()),
        TextCellValue(fee['message'] > 0 ? 'Yes' : 'No'),
        TextCellValue(fee['ptm'] ? 'Joined' : 'Missed'),
        if (isFeeEnabled) DoubleCellValue((fee['totalSavings'] as num).toDouble().roundToDouble()),
        if (isFeeEnabled) DoubleCellValue(amountDue.roundToDouble()),
      ]);
    }

    // Add totals row
    if (isFeeEnabled) {
      sheet.appendRow([]);
      final totalRow = sheet.maxRows;
      sheet.cell(CellIndex.indexByColumnRow(columnIndex: headers.length - 2, rowIndex: totalRow)).value = TextCellValue('GRAND TOTAL:');
      sheet.cell(CellIndex.indexByColumnRow(columnIndex: headers.length - 2, rowIndex: totalRow)).cellStyle = CellStyle(bold: true);
      sheet.cell(CellIndex.indexByColumnRow(columnIndex: headers.length - 1, rowIndex: totalRow)).value = DoubleCellValue(totalAmountDue.roundToDouble());
      sheet.cell(CellIndex.indexByColumnRow(columnIndex: headers.length - 1, rowIndex: totalRow)).cellStyle = CellStyle(bold: true, fontColorHex: ExcelColor.fromHexString('#D32F2F'));
    }

    final fileBytes = excel.save();
    if (fileBytes != null) {
      await _saveAndNotify('Madrassa_Monthly_Report_${monthName.replaceAll(' ', '_')}.xlsx', Uint8List.fromList(fileBytes));
    }
  }

  /// Safely pulls a DateTime out of a Firestore field that might be a
  /// [Timestamp], an ISO date [String], a [DateTime], or missing/malformed.
  /// Previously this was a hard `as Timestamp?` cast, which threw and
  /// silently aborted the whole individual export for any student whose
  /// joinDate wasn't stored as a Timestamp.
  static DateTime? _parseJoinDate(dynamic raw) {
    if (raw == null) return null;
    try {
      if (raw is Timestamp) return raw.toDate();
      if (raw is DateTime) return raw;
      if (raw is String && raw.isNotEmpty) return DateTime.tryParse(raw);
    } catch (_) {}
    return null;
  }

  static Future<void> exportIndividualPdf({
    required MadrassaConfig config,
    required String studentId,
    required Map<String, dynamic> studentData,
    required List<dynamic> logs,
    List<DateTime> holidays = const [],
  }) async {
    try {
    // GMWF PDF theme (user, 2026-12-03).
    final fonts = await GmwfPdfFonts.load();
    final pdf = pw.Document(theme: fonts.theme);

    final monthName = DateFormat('MMMM yyyy').format(DateTime(config.year, config.month));
    final workingDays = MadrassaFeeLogic.getWorkingDaysCount(config.year, config.month, holidays);
    final fee = MadrassaFeeLogic.calculateStudentFee(
      studentId: studentId,
      studentData: studentData,
      logs: logs,
      config: config,
      totalWorkingDays: workingDays,
      holidays: holidays,
    );
    
    // Academic calculations
    // Total = before joining + every day's new lines (MadrassaHifzProgress), not the
    // student's running counter (it restarted from low numbers).
    const total = MadrassaHifzProgress.fullLines;
    final currentTotalLines = MadrassaHifzProgress.of(studentData, studentId: studentId);
    final prevHifzLines = MadrassaHifzProgress.linesBefore(studentData);

    final joinDate = MadrassaFeeLogic.parseStudentJoinDate(studentData) ?? _parseJoinDate(studentData['joinDate']);
    final joinDateStr = joinDate != null ? DateFormat('dd MMMM yyyy').format(joinDate) : 'Not Provided';
    
    final joinZero = joinDate != null ? DateTime(joinDate.year, joinDate.month, joinDate.day) : null;
    final now = DateTime.now();
    final nowZero = DateTime(now.year, now.month, now.day);
    final daysEnrolled = joinZero != null ? nowZero.difference(joinZero).inDays.clamp(1, 99999) : 1;

    final branchId = (studentData['branchId']?.toString() ?? config.id).toLowerCase().trim();
    final paymentRecord = MadrassaLocalStorage.getFeePaymentCached(branchId, config.year, config.month, studentId);
    final due = (fee['amountDue'] as num).toDouble();
    final payState = MadrassaFeeLogic.paymentState(due, paymentRecord);
    final amountPaid = payState.amountPaid;
    final isPaid = payState.isPaid && paymentRecord != null;

    double totalHistoricalPendingDues = 0.0;
    int unpaidMonthsCount = 0;
    if (joinDate != null && config.enableFees) {
      final startMonth = DateTime(joinDate.year, joinDate.month, 1);
      final endMonth = DateTime(DateTime.now().year, DateTime.now().month, 1);
      DateTime iter = DateTime(endMonth.year, endMonth.month, 1);
      while (!iter.isBefore(startMonth)) {
        final y = iter.year;
        final m = iter.month;
        final pRec = MadrassaLocalStorage.getFeePaymentCached(branchId, y, m, studentId);
        final mConf = config.copyWith(year: y, month: m);
        final mWorkingDays = MadrassaFeeLogic.getWorkingDaysCount(y, m, holidays);
        final mLogs = MadrassaLocalStorage.getLogsForMonthCached(branchId, y, m);
        final mFee = MadrassaFeeLogic.calculateStudentFee(
          studentId: studentId,
          studentData: studentData,
          logs: mLogs,
          config: mConf,
          totalWorkingDays: mWorkingDays,
          holidays: holidays,
        );
        final mDue = ((mFee['amountDue'] as num?) ?? 0.0).toDouble();
        final mState = MadrassaFeeLogic.paymentState(mDue, pRec);
        final activeDays = (mFee['activeWorkingDays'] as num?)?.toInt() ?? 0;
        if (activeDays > 0 && !mState.isPaid && mState.balanceDue > 0) {
          totalHistoricalPendingDues += mState.balanceDue;
          unpaidMonthsCount++;
        }
        if (iter.month == 1) {
          iter = DateTime(iter.year - 1, 12, 1);
        } else {
          iter = DateTime(iter.year, iter.month - 1, 1);
        }
      }
    }
    
    final acad = getAcademicProgress(studentId: studentId, logs: logs);
    final linesMemorized = acad['linesMemorized'] as int;
    final latestSabkiPara = acad['sabkiPara'] as int;
    final latestSabkiRatio = acad['sabkiRatio'] as String;
    final latestManzilPara = acad['manzilPara'] as int;
    final latestManzilRatio = acad['manzilRatio'] as String;

    final linesMemorizedHere = (currentTotalLines - prevHifzLines).clamp(0, total);
    final double overallPace = (linesMemorizedHere / daysEnrolled).clamp(0.0, total.toDouble());
    final remainingLines = (total - currentTotalLines).clamp(0, total);
    final double daysRemaining = overallPace > 0.0001 ? (remainingLines / overallPace) : 0.0;
    final paceWeekly = overallPace * 7;
    
    String estCompletionStr = '—';
    if (overallPace > 0) {
      final int totalDays = daysRemaining.round();
      final int years = totalDays ~/ 365;
      final int months = (totalDays % 365) ~/ 30;
      final int remainingDays = (totalDays % 365) % 30;
      final parts = <String>[];
      if (years > 0) parts.add('$years ${years == 1 ? "yr" : "yrs"}');
      if (months > 0) parts.add('$months ${months == 1 ? "mo" : "mos"}');
      if (years == 0 && months == 0) parts.add('$remainingDays ${remainingDays == 1 ? "day" : "days"}');
      estCompletionStr = parts.join(', ');
    }

    final photoUrl = studentData['photoUrl'];

    // Wrapped in an async closure (rather than calling Uri.parse / http.get
    // directly inside the Future.wait list) so a malformed photoUrl throws
    // *inside* the future and gets caught here, instead of throwing
    // synchronously and killing the whole export before it starts.
    //
    // FIX — photo not showing: the timeout was 1200ms, which is too short
    // for a real Firebase Storage download URL (auth/redirect roundtrip +
    // actual image bytes) on anything but a very fast connection. The
    // request would get cancelled before it completed and the photo would
    // silently never appear. Bumped to 8s, and now logs *why* a fetch
    // failed (bad status code vs. timeout vs. parse error) instead of
    // swallowing every failure silently.
    Future<http.Response?> fetchPhoto() async {
      if (photoUrl == null || photoUrl.toString().trim().isEmpty) return null;
      try {
        final uri = Uri.tryParse(photoUrl.toString().trim());
        if (uri == null) {
          debugPrint('Student photo: could not parse photoUrl "$photoUrl"');
          return null;
        }
        final response = await http.get(uri).timeout(const Duration(seconds: 8));
        if (response.statusCode != 200) {
          debugPrint('Student photo fetch failed: HTTP ${response.statusCode} for $uri');
          return null;
        }
        return response;
      } catch (e) {
        debugPrint('Student photo fetch failed: $e');
        return null;
      }
    }

    // Fetch assets concurrently to maximize speed and bypass slow network hangs
    final List<dynamic> results = await Future.wait([
      rootBundle.load('assets/logo/gmwf-1.webp'),
      fetchPhoto(),
    ]);

    final logoData = results[0] as ByteData;
    final logoImage = pw.MemoryImage(logoData.buffer.asUint8List());

    pw.Widget? studentPhotoWidget;
    final photoResponse = results[1] as http.Response?;
    if (photoResponse != null && photoResponse.statusCode == 200) {
      try {
        final image = pw.MemoryImage(photoResponse.bodyBytes);
        studentPhotoWidget = pw.Container(
          width: 72,
          height: 72,
          decoration: pw.BoxDecoration(
            shape: pw.BoxShape.circle,
            border: pw.Border.all(color: GmwfPdfColors.accent, width: 1.5),
          ),
          padding: const pw.EdgeInsets.all(2),
          child: pw.ClipOval(
            child: pw.Image(image, fit: pw.BoxFit.cover),
          ),
        );
      } catch (e) {
        debugPrint('Failed to parse student photo: $e');
      }
    }

    String formatRatio(String ratio) {
      if (ratio == '1/4') return 'Pao (1/4)';
      if (ratio == '1/2') return 'Nisf (1/2)';
      if (ratio == '3/4') return 'Salasa (3/4)';
      if (ratio == '1') return 'Para (1)';
      if (ratio == 'nahi_sunaya') return 'Did not recite';
      return ratio.isEmpty ? '-' : ratio;
    }

    // Urdu names go through fonts.urdu (Amiri, right-to-left; the pdf package
    // joins the letters itself — pre-reshaping printed them backwards).
    final studentNameRaw = '${studentData['name'] ?? ''}';
    final nameHasUrdu = RegExp(r'[\u0600-\u06FF\u0750-\u077F\uFB50-\uFDFF\uFE70-\uFEFF]').hasMatch(studentNameRaw);
    final studentName = studentNameRaw.trim();

    // ── Layout on the GMWF PDF theme (user, 2026-12-03) ─────────────────────
    final isCurrentMonth = config.year == now.year && config.month == now.month;
    final countedDays = (fee['workingDays'] as num?)?.toInt() ?? workingDays;
    final activeDays = (fee['activeWorkingDays'] as num?)?.toInt() ?? 0;
    final present = (fee['present'] as num?)?.toInt() ?? 0;
    final leave = (fee['leave'] as num?)?.toInt() ?? 0;
    final absent = (fee['absent'] as num?)?.toInt() ?? 0;
    final uniformDays = (fee['uniform'] as num?)?.toInt() ?? 0;
    final replyDays = (fee['message'] as num?)?.toInt() ?? 0;
    final proRated = ((fee['proRatedBaseFee'] as num?) ?? config.baseFee).toDouble();
    final nothingDue = due <= 0.5;

    String rs(num v) => NumberFormat('#,##0').format(v.round());
    String ptmLabel() {
      if (fee['ptm'] == true) return 'attended';
      if (fee['ptmNotHeld'] == true) return 'no PTM held this month';
      if (fee['ptmNotYet'] == true) return 'PTM not held yet';
      if (((fee['ptmSavings'] as num?) ?? 0) > 0) return 'not needed';
      return 'missed';
    }

    pw.Widget section(String title) => pw.Padding(
          padding: const pw.EdgeInsets.only(top: 12, bottom: 5),
          child: pw.Row(children: [
            pw.Container(width: 3, height: 11, color: GmwfPdfColors.accent),
            pw.SizedBox(width: 6),
            pw.Text(title.toUpperCase(), style: fonts.style(8, b: true, color: GmwfPdfColors.brand)),
          ]),
        );
    pw.Widget stat(String label, String value, {String? sub, PdfColor color = GmwfPdfColors.ink}) => pw.Expanded(
          child: pw.Container(
            padding: const pw.EdgeInsets.symmetric(horizontal: 9, vertical: 7),
            decoration: pw.BoxDecoration(
              color: GmwfPdfColors.white,
              border: pw.Border.all(color: GmwfPdfColors.border, width: 0.6),
              borderRadius: pw.BorderRadius.circular(6),
            ),
            child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
              pw.Text(label, style: fonts.style(7, semi: true, color: GmwfPdfColors.muted)),
              pw.SizedBox(height: 2),
              pw.Text(value, style: fonts.style(13, b: true, color: color)),
              if (sub != null) pw.Text(sub, style: fonts.style(6.5, color: GmwfPdfColors.muted)),
            ]),
          ),
        );
    pw.Widget line(String label, String value, {String? note, PdfColor valueColor = GmwfPdfColors.ink, bool last = false, bool strong = false}) =>
        pw.Container(
          padding: const pw.EdgeInsets.symmetric(vertical: 6),
          decoration: last
              ? null
              : const pw.BoxDecoration(border: pw.Border(bottom: pw.BorderSide(color: GmwfPdfColors.border, width: 0.4))),
          child: pw.Row(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
            pw.Expanded(
              child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
                pw.Text(label, style: fonts.style(9, semi: strong, color: GmwfPdfColors.ink)),
                if (note != null) pw.Text(note, style: fonts.style(7, color: GmwfPdfColors.muted)),
              ]),
            ),
            pw.SizedBox(width: 10),
            pw.Text(value, style: fonts.style(9, b: true, color: valueColor)),
          ]),
        );
    pw.Widget card(List<pw.Widget> children) => pw.Container(
          padding: const pw.EdgeInsets.symmetric(horizontal: 12, vertical: 2),
          decoration: pw.BoxDecoration(
            color: GmwfPdfColors.white,
            border: pw.Border.all(color: GmwfPdfColors.border, width: 0.6),
            borderRadius: pw.BorderRadius.circular(6),
          ),
          child: pw.Column(children: children),
        );

    final statusText = isPaid ? 'PAID' : (nothingDue ? 'NOTHING DUE' : 'TO PAY');
    final statusAmount = isPaid ? 'Rs ${rs(amountPaid)}' : 'Rs ${rs(nothingDue ? 0 : payState.balanceDue)}';
    final statusGood = isPaid || nothingDue;

    pdf.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.fromLTRB(28, 24, 28, 22),
        header: (pw.Context context) {
          if (context.pageNumber > 1) return pw.SizedBox();
          return pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.stretch, children: [
            pw.Container(
              padding: const pw.EdgeInsets.symmetric(horizontal: 14, vertical: 11),
              decoration: const pw.BoxDecoration(
                color: GmwfPdfColors.brand,
                borderRadius: pw.BorderRadius.vertical(top: pw.Radius.circular(6)),
              ),
              child: pw.Row(children: [
                pw.ClipOval(
                  child: pw.Container(
                    color: GmwfPdfColors.white,
                    width: 36,
                    height: 36,
                    padding: const pw.EdgeInsets.all(2),
                    child: pw.Image(logoImage, fit: pw.BoxFit.contain),
                  ),
                ),
                pw.SizedBox(width: 10),
                pw.Expanded(
                  child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
                    pw.Text('GULZAR MADINA WELFARE  ·  MADRASSA', style: fonts.style(7.5, semi: true, color: GmwfPdfColors.brandOnDark)),
                    pw.SizedBox(height: 2),
                    pw.Text('Student report  ·  $monthName', style: fonts.style(15, b: true, color: GmwfPdfColors.white)),
                  ]),
                ),
                if (isCurrentMonth)
                  pw.Text('Up to ${DateFormat('dd MMM yyyy').format(now)}\n(month not over)',
                      textAlign: pw.TextAlign.right, style: fonts.style(7.5, color: GmwfPdfColors.brandOnDark)),
              ]),
            ),
            GmwfPdf.goldRule(),
            pw.SizedBox(height: 10),
          ]);
        },
        footer: (pw.Context context) => pw.Container(
          padding: const pw.EdgeInsets.only(top: 6),
          decoration: const pw.BoxDecoration(border: pw.Border(top: pw.BorderSide(color: GmwfPdfColors.border, width: 0.5))),
          child: pw.Row(mainAxisAlignment: pw.MainAxisAlignment.spaceBetween, children: [
            pw.Text('Gulzar Madina Welfare  ·  Madrassa student report', style: fonts.style(7, color: GmwfPdfColors.muted)),
            pw.Text('Printed ${DateFormat('dd MMM yyyy, h:mm a').format(now)}  ·  Page ${context.pageNumber} of ${context.pagesCount}',
                style: fonts.style(7, color: GmwfPdfColors.muted)),
          ]),
        ),
        build: (pw.Context context) => [
          // ── Student card ──────────────────────────────────────────────
          pw.Container(
            padding: const pw.EdgeInsets.all(12),
            decoration: pw.BoxDecoration(
              color: GmwfPdfColors.brandSoft,
              border: pw.Border.all(color: GmwfPdfColors.brandLine, width: 0.8),
              borderRadius: pw.BorderRadius.circular(8),
            ),
            child: pw.Row(crossAxisAlignment: pw.CrossAxisAlignment.center, children: [
              if (studentPhotoWidget != null) ...[studentPhotoWidget, pw.SizedBox(width: 12)],
              pw.Expanded(
                child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
                  nameHasUrdu
                      ? fonts.urdu(studentName, size: 17, align: pw.TextAlign.left)
                      : pw.Text(studentName, style: fonts.style(16, b: true)),
                  pw.SizedBox(height: 4),
                  pw.Text('Roll no. ${studentData['rollNumber'] ?? '-'}   ·   Joined $joinDateStr',
                      style: fonts.style(8.5, color: GmwfPdfColors.text2)),
                ]),
              ),
              if (config.enableFees) ...[
                pw.SizedBox(width: 10),
                pw.Container(
                  padding: const pw.EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                  decoration: pw.BoxDecoration(
                    color: statusGood ? GmwfPdfColors.white : GmwfPdfColors.dangerSoft,
                    border: pw.Border.all(color: statusGood ? GmwfPdfColors.brandLine : GmwfPdfColors.danger, width: 0.8),
                    borderRadius: pw.BorderRadius.circular(6),
                  ),
                  child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.end, children: [
                    pw.Text(statusText, style: fonts.style(7, b: true, color: statusGood ? GmwfPdfColors.brandMid : GmwfPdfColors.danger)),
                    pw.SizedBox(height: 2),
                    pw.Text(statusAmount, style: fonts.style(15, b: true, color: statusGood ? GmwfPdfColors.brand : GmwfPdfColors.danger)),
                  ]),
                ),
              ],
            ]),
          ),

          // ── This month ───────────────────────────────────────────────
          section('This month'),
          pw.Row(children: [
            stat('Working days', '$activeDays', sub: activeDays < countedDays ? 'of $countedDays for the madrassa' : 'Sundays & holidays not counted'),
            pw.SizedBox(width: 6),
            stat('Present', '$present', color: GmwfPdfColors.success),
            pw.SizedBox(width: 6),
            stat('Leave', '$leave', sub: 'approved leave', color: GmwfPdfColors.warning),
            pw.SizedBox(width: 6),
            stat('Absent', '$absent', color: absent > 0 ? GmwfPdfColors.danger : GmwfPdfColors.ink),
            pw.SizedBox(width: 6),
            stat('Clean uniform', '$uniformDays/$activeDays', color: GmwfPdfColors.info),
            pw.SizedBox(width: 6),
            stat('Replies', '$replyDays/$activeDays', color: GmwfPdfColors.info),
          ]),

          // ── Quran progress ───────────────────────────────────────────
          section('Quran progress'),
          card([
            line('Lines memorised this month', '$linesMemorized lines'),
            line('Total memorised', '$currentTotalLines of 8,640 (${(currentTotalLines / 8640 * 100).toStringAsFixed(1)}%)'),
            line('Latest Sabki',
                latestSabkiPara > 0 ? 'Para $latestSabkiPara (${formatRatio(latestSabkiRatio)})' : (latestSabkiRatio == 'nahi_sunaya' ? 'Did not recite' : 'No recitation')),
            line('Latest Manzil',
                latestManzilPara > 0 ? 'Para $latestManzilPara (${formatRatio(latestManzilRatio)})' : (latestManzilRatio == 'nahi_sunaya' ? 'Did not recite' : 'No recitation')),
            line('Lines left', '$remainingLines lines'),
            line('Pace', '${paceWeekly.toStringAsFixed(1)} lines a week'),
            line('Expected to finish in', estCompletionStr, last: true),
          ]),

          // ── Fee ──────────────────────────────────────────────────────
          if (config.enableFees) ...[
            section('Fee for $monthName'),
            card([
              line('Monthly fee', 'Rs ${rs(config.baseFee)}'),
              if (config.baseFee - proRated > 0.5)
                line('Fewer days enrolled', '- Rs ${rs(config.baseFee - proRated)}',
                    note: '$activeDays of $countedDays working days', valueColor: GmwfPdfColors.brandMid),
              line('Attendance saving', '- Rs ${rs((fee['attSavings'] as num?) ?? 0)}',
                  note: '${present + leave} of $activeDays days present or on leave', valueColor: GmwfPdfColors.brandMid),
              line('Clean uniform saving', '- Rs ${rs((fee['uniSavings'] as num?) ?? 0)}',
                  note: '$uniformDays of $activeDays days', valueColor: GmwfPdfColors.brandMid),
              line('Message reply saving', '- Rs ${rs((fee['msgSavings'] as num?) ?? 0)}',
                  note: '$replyDays of $activeDays days', valueColor: GmwfPdfColors.brandMid),
              line('PTM saving', '- Rs ${rs((fee['ptmSavings'] as num?) ?? 0)}', note: 'PTM ${ptmLabel()}', valueColor: GmwfPdfColors.brandMid, last: true),
            ]),
            pw.SizedBox(height: 6),
            pw.Container(
              padding: const pw.EdgeInsets.symmetric(horizontal: 12, vertical: 9),
              decoration: pw.BoxDecoration(
                color: GmwfPdfColors.brand,
                borderRadius: pw.BorderRadius.circular(6),
              ),
              child: pw.Row(mainAxisAlignment: pw.MainAxisAlignment.spaceBetween, children: [
                pw.Text('To pay for this month', style: fonts.style(10, b: true, color: GmwfPdfColors.white)),
                pw.Text('Rs ${rs(nothingDue ? 0 : due)}', style: fonts.style(15, b: true, color: GmwfPdfColors.white)),
              ]),
            ),
            pw.Padding(
              padding: const pw.EdgeInsets.only(top: 4, left: 2),
              child: pw.Text(
                isPaid
                    ? 'Paid: Rs ${rs(amountPaid)}'
                    : (nothingDue
                        ? 'Nothing to pay this month.'
                        : (payState.isPartial
                            ? 'Paid Rs ${rs(amountPaid)}${payState.discount > 0 ? ' + concession Rs ${rs(payState.discount)}' : ''} — still to pay Rs ${rs(payState.balanceDue)}'
                            : 'Not paid yet.')),
                style: fonts.style(8, semi: true, color: statusGood ? GmwfPdfColors.brandMid : GmwfPdfColors.danger),
              ),
            ),
            if (totalHistoricalPendingDues > 0) ...[
              pw.SizedBox(height: 6),
              pw.Container(
                padding: const pw.EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: pw.BoxDecoration(
                  color: GmwfPdfColors.dangerSoft,
                  border: pw.Border.all(color: GmwfPdfColors.danger, width: 0.6),
                  borderRadius: pw.BorderRadius.circular(6),
                ),
                child: pw.Row(mainAxisAlignment: pw.MainAxisAlignment.spaceBetween, children: [
                  pw.Text('Unpaid, all months ($unpaidMonthsCount)', style: fonts.style(9, b: true, color: GmwfPdfColors.danger)),
                  pw.Text('Rs ${rs(totalHistoricalPendingDues)}', style: fonts.style(11, b: true, color: GmwfPdfColors.danger)),
                ]),
              ),
            ],
            pw.SizedBox(height: 8),
            pw.Container(
              padding: const pw.EdgeInsets.symmetric(horizontal: 10, vertical: 7),
              decoration: pw.BoxDecoration(
                color: GmwfPdfColors.accentSoft,
                border: pw.Border.all(color: GmwfPdfColors.accentLine, width: 0.6),
                borderRadius: pw.BorderRadius.circular(6),
              ),
              child: pw.Text(
                'How the fee is counted: each saving is shared over the working days. Sundays, holidays and days the madrassa '
                'was closed are not counted. Nothing is asked of a student on approved leave (it counts as present, clean uniform '
                'and replied). A reply sent on Sunday counts for Saturday.',
                style: fonts.style(7.5, color: GmwfPdfColors.accentStrong),
              ),
            ),
          ],
        ],
      ),
    );

    final bytes = await pdf.save();
    await _saveAndNotify('Report_${studentData['name']}_$monthName.pdf', bytes);
    } catch (e, st) {
      debugPrint('Individual PDF export failed: $e\n$st');
      final context = navigatorKey.currentContext;
      if (context != null) {
        AppToast.showSnackBar(context, 
          SnackBar(content: Text('Failed to generate report: $e')),
        );
      }
      rethrow;
    }
  }

  static Future<void> exportIndividualExcel({
    required MadrassaConfig config,
    required String studentId,
    required Map<String, dynamic> studentData,
    required List<dynamic> logs,
    List<DateTime> holidays = const [],
  }) async {
    try {
    final excel = Excel.createExcel();
    final String sheetName = 'Report Card';
    excel.rename('Sheet1', sheetName);
    final Sheet sheet = excel[sheetName];
    excel.setDefaultSheet(sheetName);
    
    final monthName = DateFormat('MMMM yyyy').format(DateTime(config.year, config.month));
    final workingDays = MadrassaFeeLogic.getWorkingDaysCount(config.year, config.month, holidays);
    final fee = MadrassaFeeLogic.calculateStudentFee(
      studentId: studentId,
      studentData: studentData,
      logs: logs,
      config: config,
      totalWorkingDays: workingDays,
      holidays: holidays,
    );

    // Academic calculations
    // Total = before joining + every day's new lines (MadrassaHifzProgress).
    const total = MadrassaHifzProgress.fullLines;
    final currentTotalLines = MadrassaHifzProgress.of(studentData, studentId: studentId);
    final prevHifzLines = MadrassaHifzProgress.linesBefore(studentData);

    final joinDate = _parseJoinDate(studentData['joinDate']);
    final joinDateStr = joinDate != null ? DateFormat('dd MMMM yyyy').format(joinDate) : 'Not Provided';
    
    final joinZero = joinDate != null ? DateTime(joinDate.year, joinDate.month, joinDate.day) : null;
    final now = DateTime.now();
    final nowZero = DateTime(now.year, now.month, now.day);
    final daysEnrolled = joinZero != null ? nowZero.difference(joinZero).inDays.clamp(1, 99999) : 1;
    
    final acad = getAcademicProgress(studentId: studentId, logs: logs);
    final attendanceDetails = getAttendanceDetails(studentId: studentId, logs: logs);
    final linesMemorized = acad['linesMemorized'] as int;
    final latestSabkiPara = acad['sabkiPara'] as int;
    final latestSabkiRatio = acad['sabkiRatio'] as String;
    final latestManzilPara = acad['manzilPara'] as int;
    final latestManzilRatio = acad['manzilRatio'] as String;

    String joinDates(List<String> dates) => dates.isEmpty ? 'None' : dates.join(', ');

    final linesMemorizedHere = (currentTotalLines - prevHifzLines).clamp(0, total);
    final double overallPace = (linesMemorizedHere / daysEnrolled).clamp(0.0, total.toDouble());
    final remainingLines = (total - currentTotalLines).clamp(0, total);
    final double daysRemaining = overallPace > 0.0001 ? (remainingLines / overallPace) : 0.0;
    final paceWeekly = overallPace * 7;
    
    String estCompletionStr = '—';
    if (overallPace > 0) {
      final int totalDays = daysRemaining.round();
      final int years = totalDays ~/ 365;
      final int months = (totalDays % 365) ~/ 30;
      final int remainingDays = (totalDays % 365) % 30;
      final parts = <String>[];
      if (years > 0) parts.add('$years ${years == 1 ? "year" : "years"}');
      if (months > 0) parts.add('$months ${months == 1 ? "month" : "months"}');
      if (years == 0 && months == 0) parts.add('$remainingDays ${remainingDays == 1 ? "day" : "days"}');
      estCompletionStr = parts.join(', ');
    }

    // Styling
    final headerStyle = CellStyle(
      bold: true,
      backgroundColorHex: ExcelColor.fromHexString('#008080'), // Teal
      fontColorHex: ExcelColor.fromHexString('#FFFFFF'),
    );
    final labelStyle = CellStyle(bold: true, backgroundColorHex: ExcelColor.fromHexString('#E0F2F1')); // Light Teal
    final totalStyle = CellStyle(bold: true, fontColorHex: ExcelColor.fromHexString('#D32F2F'), fontSize: 12);

    sheet.setColumnWidth(0, 25);
    sheet.setColumnWidth(1, 35);

    // Header Branding
    try {
      final ByteData data = await rootBundle.load('assets/logo/gmwf-1.webp');
      final Uint8List imageBytes = data.buffer.asUint8List();
      (excel as dynamic).insertImage(sheetName, imageBytes, 0, 0);
    } catch (e) {
      debugPrint("Excel Logo Error: $e");
    }

    // Title Section
    var titleCell = sheet.cell(CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: 0));
    titleCell.value = TextCellValue('Gulzar Madina Welfare Foundation');
    titleCell.cellStyle = CellStyle(bold: true, fontSize: 16, fontColorHex: ExcelColor.fromHexString('#008080')); // Teal
    sheet.merge(CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: 0), CellIndex.indexByColumnRow(columnIndex: 5, rowIndex: 1));

    sheet.cell(CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: 2)).value = TextCellValue('Student Report Card - $monthName');
    sheet.cell(CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: 2)).cellStyle = CellStyle(italic: true, fontColorHex: ExcelColor.fromHexString('#004D40'));
    sheet.merge(CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: 2), CellIndex.indexByColumnRow(columnIndex: 5, rowIndex: 2));

    if (config.year == DateTime.now().year && config.month == DateTime.now().month) {
      var statusCell = sheet.cell(CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: 3));
      statusCell.value = TextCellValue('Report Status: Data compiled till today (${DateFormat('yyyy-MM-dd').format(DateTime.now())})');
      statusCell.cellStyle = CellStyle(italic: true, fontColorHex: ExcelColor.fromHexString('#C62828'));
      sheet.merge(CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: 3), CellIndex.indexByColumnRow(columnIndex: 5, rowIndex: 3));
    }
    
    // Info Section
    int r = 5;
    void addInfo(String label, String value) {
      sheet.cell(CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: r)).value = TextCellValue(label);
      sheet.cell(CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: r)).cellStyle = labelStyle;
      sheet.cell(CellIndex.indexByColumnRow(columnIndex: 1, rowIndex: r)).value = TextCellValue(value);
      r++;
    }

    addInfo('Student Name', '${studentData['name'] ?? ''}');
    addInfo('Roll Number', '${studentData['rollNumber'] ?? ''}');
    addInfo('Class', studentData['class'] ?? 'Hifz');
    addInfo('Joining Date', joinDateStr);
    
    r++; // Spacer
    
    // Stats Header
    var statsHeader = sheet.cell(CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: r));
    statsHeader.value = TextCellValue('ACADEMIC PROGRESS');
    statsHeader.cellStyle = headerStyle;
    sheet.merge(CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: r), CellIndex.indexByColumnRow(columnIndex: 1, rowIndex: r));
    r++;

    void addStat(String label, dynamic val) {
      sheet.cell(CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: r)).value = TextCellValue(label);
      sheet.cell(CellIndex.indexByColumnRow(columnIndex: 1, rowIndex: r)).value = val is int ? IntCellValue(val) : TextCellValue(val.toString());
      r++;
    }

    String formatRatio(String ratio) {
      if (ratio == '1/4') return 'Pao (1/4)';
      if (ratio == '1/2') return 'Nisf (1/2)';
      if (ratio == '3/4') return 'Salasa (3/4)';
      if (ratio == '1') return 'Para (1)';
      if (ratio == 'nahi_sunaya') return 'Did not recite';
      return ratio.isEmpty ? '-' : ratio;
    }

    addStat('Present Days', fee['present']);
    addStat('Absent Days', fee['absent']);
    addStat('Leave Days', fee['leave']);
    addStat('Uniform Clean Days', '${fee['uniform']}/${fee['activeWorkingDays']}');
    addStat('Lines Memorized This Month', linesMemorized);
    addStat('Total Cumulative Lines', '$currentTotalLines / 8,640 (${(currentTotalLines / 8640 * 100).toStringAsFixed(1)}%)');
    addStat('Latest Sabki Progress', latestSabkiPara > 0 ? 'Para $latestSabkiPara (${formatRatio(latestSabkiRatio)})' : (latestSabkiRatio == 'nahi_sunaya' ? 'Did not recite' : 'No recitation'));
    addStat('Latest Manzil Progress', latestManzilPara > 0 ? 'Para $latestManzilPara (${formatRatio(latestManzilRatio)})' : (latestManzilRatio == 'nahi_sunaya' ? 'Did not recite' : 'No recitation'));
    addStat('Remaining Lines', remainingLines);
    addStat('Weekly Pace', '${paceWeekly.toStringAsFixed(1)} lines/week');
    addStat('Est. Completion Time', estCompletionStr);
    
    if (config.enableFees) {
      r++; // Spacer

      // Financial Header
      var finHeader = sheet.cell(CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: r));
      finHeader.value = TextCellValue('FINANCIAL SUMMARY');
      finHeader.cellStyle = headerStyle;
      sheet.merge(CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: r), CellIndex.indexByColumnRow(columnIndex: 1, rowIndex: r));
      r++;

      void addFin(String label, double val, {bool isTotal = false}) {
        sheet.cell(CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: r)).value = TextCellValue(label);
        if (isTotal) sheet.cell(CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: r)).cellStyle = labelStyle;
        
        var valCell = sheet.cell(CellIndex.indexByColumnRow(columnIndex: 1, rowIndex: r));
        valCell.value = DoubleCellValue(val.roundToDouble());
        if (isTotal) valCell.cellStyle = totalStyle;
        r++;
      }

      addFin('Base Fee', config.baseFee.toDouble());
      addFin('Attendance Savings', (fee['attSavings'] as num).toDouble());
      addFin('Uniform Savings', (fee['uniSavings'] as num).toDouble());
      addFin('Message Savings', (fee['msgSavings'] as num).toDouble());
      addFin('PTM Savings', (fee['ptmSavings'] as num).toDouble());
      r++;
      addFin('TOTAL AMOUNT DUE', (fee['amountDue'] as num).toDouble(), isTotal: true);
    }

    r++; // Spacer

    // Attendance & Compliance Details Header (kept in Excel — only removed
    // from the PDF per request)
    var detailsHeader = sheet.cell(CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: r));
    detailsHeader.value = TextCellValue('ATTENDANCE & COMPLIANCE DETAILS');
    detailsHeader.cellStyle = headerStyle;
    sheet.merge(CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: r), CellIndex.indexByColumnRow(columnIndex: 1, rowIndex: r));
    r++;

    void addDetailRow(String label, List<String> dates) {
      sheet.cell(CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: r)).value = TextCellValue(label);
      sheet.cell(CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: r)).cellStyle = labelStyle;
      sheet.cell(CellIndex.indexByColumnRow(columnIndex: 1, rowIndex: r)).value = TextCellValue(joinDates(dates));
      r++;
    }

    addDetailRow('Absent Dates', attendanceDetails['absent']!);
    addDetailRow('Leave Dates', attendanceDetails['leave']!);
    addDetailRow('Uniform Not Proper', attendanceDetails['uniformNotProper']!);
    addDetailRow('Message Not Replied', attendanceDetails['messageNotReplied']!);

    final fileBytes = excel.save();
    if (fileBytes != null) {
      await _saveAndNotify('Report_${studentData['name']}_$monthName.xlsx', Uint8List.fromList(fileBytes));
    }
    } catch (e, st) {
      debugPrint('Individual Excel export failed: $e\n$st');
      final context = navigatorKey.currentContext;
      if (context != null) {
        AppToast.showSnackBar(context, 
          SnackBar(content: Text('Failed to generate report: $e')),
        );
      }
      rethrow;
    }
  }

  static Future<void> exportDailyPdf({
    required MadrassaConfig config,
    required DateTime selectedDate,
    required List<dynamic> students,
    required Map<String, dynamic> logData,
  }) async {
    if (_amiriFont == null) {
      final amiriData = await rootBundle.load('assets/fonts/Amiri-Regular.ttf');
      _amiriFont = pw.Font.ttf(amiriData);
    }

    final pdf = pw.Document(
      theme: pw.ThemeData.withFont(
        base: pw.Font.helvetica(),
        bold: pw.Font.helveticaBold(),
      ),
    );

    final dateStr = DateFormat('dd-MM-yyyy').format(selectedDate);
    final dateLabelStr = DateFormat('dd MMMM yyyy').format(selectedDate);
    final logoData = await rootBundle.load('assets/logo/gmwf-1.webp');
    final logoImage = pw.MemoryImage(logoData.buffer.asUint8List());

    // Calculate attendance stats
    int presentCount = 0;
    int leaveCount = 0;
    int absentCount = 0;

    for (final s in students) {
      final sId = s is DocumentSnapshot ? s.id : (s as Map)['id']?.toString() ?? '';
      final log = _asStringMap(logData[sId]) ?? {};
      final att = log['attendance']?.toString() ?? 'absent';
      if (att == 'present') {
        presentCount++;
      } else if (att == 'leave') {
        leaveCount++;
      } else {
        absentCount++;
      }
    }

    String formatRatioCompact(String ratio) {
      if (ratio == '1/4') return '1/4';
      if (ratio == '1/2') return '1/2';
      if (ratio == '3/4') return '3/4';
      if (ratio == '1') return '1';
      if (ratio == 'nahi_sunaya') return 'NS';
      return ratio;
    }

    pdf.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.all(32),
        header: (pw.Context context) => pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            pw.Container(
              padding: const pw.EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              decoration: const pw.BoxDecoration(
                color: PdfColor.fromInt(0xFF00695C),
                borderRadius: pw.BorderRadius.all(pw.Radius.circular(8)),
              ),
              child: pw.Row(
                mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                children: [
                  pw.Column(
                    crossAxisAlignment: pw.CrossAxisAlignment.start,
                    children: [
                      pw.Text(
                        'Gulzar Madina Madrassa',
                        style: pw.TextStyle(
                          fontSize: 18,
                          fontWeight: pw.FontWeight.bold,
                          color: PdfColors.white,
                        ),
                      ),
                      pw.SizedBox(height: 4),
                      pw.Text(
                        'Daily Progress Report - $dateLabelStr',
                        style: const pw.TextStyle(
                          fontSize: 11,
                          color: PdfColors.teal50,
                        ),
                      ),
                    ],
                  ),
                  pw.ClipOval(
                    child: pw.Container(
                      color: PdfColors.white,
                      width: 36,
                      height: 36,
                      child: pw.Image(logoImage, fit: pw.BoxFit.contain),
                    ),
                  ),
                ],
              ),
            ),
            pw.SizedBox(height: 16),
          ],
        ),
        build: (pw.Context context) {
          return [
            // Stats summary row
            pw.Container(
              padding: const pw.EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: pw.BoxDecoration(
                color: const PdfColor.fromInt(0xFFF1F5F9),
                borderRadius: pw.BorderRadius.circular(6),
                border: pw.Border.all(color: const PdfColor.fromInt(0xFFCBD5E1), width: 0.5),
              ),
              child: pw.Row(
                mainAxisAlignment: pw.MainAxisAlignment.spaceAround,
                children: [
                  _totalChip('Total Students', '${students.length}'),
                  _totalChip('Present', '$presentCount'),
                  _totalChip('Leave', '$leaveCount'),
                  _totalChip('Absent', '$absentCount'),
                ],
              ),
            ),
            pw.SizedBox(height: 16),
            
            // Student list table
            pw.TableHelper.fromTextArray(
              headers: const [
                '#', 'Student', 'Roll', 'Attendance', 'Reply', 'Uniform', 'Sabak', 'Sabki', 'Manzil'
              ],
              data: List.generate(students.length, (i) {
                final s = students[i];
                final sData = s is DocumentSnapshot ? (_asStringMap(s.data()) ?? <String, dynamic>{}) : Map<String, dynamic>.from(s as Map);
                final sId = s is DocumentSnapshot ? s.id : (s as Map)['id']?.toString() ?? '';
                final log = _asStringMap(logData[sId]) ?? {};
                
                final att = log['attendance']?.toString() ?? 'absent';
                final uni = log['uniform'] == true;
                final parentReplied = log['parentReplied'] == true;

                String attText = 'Absent';
                if (att == 'present') {
                  attText = 'Present';
                } else if (att == 'leave') {
                  attText = 'Leave';
                }

                String replyText = parentReplied ? 'Yes' : 'No';

                String uniformText = '-';
                String sabakText = '-';
                String sabkiText = '-';
                String manzilText = '-';

                if (att == 'present') {
                  uniformText = uni ? 'Clean' : 'Not Clean';
                  
                  final int lines = (log.containsKey('sabakLines') && log['sabakLines'] != null)
                      ? ((log['sabakLines'] as num?)?.toInt() ?? 0)
                      : (log['currentLines'] is int ? log['currentLines'] as int : (int.tryParse(log['currentLines']?.toString() ?? '') ?? 0));
                  sabakText = lines > 0 ? '$lines lines' : '-';

                  final int sabkiPara = log['sabkiPara'] is int ? log['sabkiPara'] as int : (int.tryParse(log['sabkiPara']?.toString() ?? '') ?? 0);
                  final String sabkiRatio = log['sabkiRatio']?.toString() ?? '';
                  sabkiText = sabkiPara > 0
                      ? 'Para $sabkiPara (${formatRatioCompact(sabkiRatio)})'
                      : (sabkiRatio == 'nahi_sunaya' ? 'NS' : '-');

                  final int manzilPara = log['manzilPara'] is int ? log['manzilPara'] as int : (int.tryParse(log['manzilPara']?.toString() ?? '') ?? 0);
                  final String manzilRatio = log['manzilRatio']?.toString() ?? '';
                  manzilText = manzilPara > 0
                      ? 'Para $manzilPara (${formatRatioCompact(manzilRatio)})'
                      : (manzilRatio == 'nahi_sunaya' ? 'NS' : '-');
                }

                return [
                  '${i + 1}',
                  _processUrduCell(sData['name'] ?? '', style: pw.TextStyle(fontSize: 9, fontWeight: pw.FontWeight.bold), alignment: pw.Alignment.centerLeft),
                  '${sData['rollNumber'] ?? ''}',
                  attText,
                  replyText,
                  uniformText,
                  sabakText,
                  sabkiText,
                  manzilText,
                ];
              }),
              headerStyle: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 9, color: PdfColors.white),
              cellStyle: const pw.TextStyle(fontSize: 8.5),
              headerDecoration: const pw.BoxDecoration(color: PdfColor.fromInt(0xFF00695C)),
              headerPadding: const pw.EdgeInsets.symmetric(horizontal: 4, vertical: 6),
              cellAlignment: pw.Alignment.center,
              cellAlignments: {
                0: pw.Alignment.center,
                1: pw.Alignment.centerLeft,
                2: pw.Alignment.center,
                3: pw.Alignment.center,
                4: pw.Alignment.center,
                5: pw.Alignment.center,
                6: pw.Alignment.center,
                7: pw.Alignment.center,
                8: pw.Alignment.center,
              },
              cellPadding: const pw.EdgeInsets.symmetric(horizontal: 6, vertical: 8),
              columnWidths: {
                0: const pw.FixedColumnWidth(22),
                1: const pw.FlexColumnWidth(3),
                2: const pw.FixedColumnWidth(30),
                3: const pw.FixedColumnWidth(55),
                4: const pw.FixedColumnWidth(40),
                5: const pw.FixedColumnWidth(50),
                6: const pw.FixedColumnWidth(50),
                7: const pw.FixedColumnWidth(60),
                8: const pw.FixedColumnWidth(60),
              },
              border: pw.TableBorder(
                horizontalInside: const pw.BorderSide(color: PdfColor.fromInt(0xFFE2E8F0), width: 0.5),
                verticalInside: const pw.BorderSide(color: PdfColor.fromInt(0xFFE2E8F0), width: 0.5),
                top: const pw.BorderSide(color: PdfColor.fromInt(0xFF00695C), width: 0.75),
                bottom: const pw.BorderSide(color: PdfColor.fromInt(0xFF00695C), width: 0.75),
                left: const pw.BorderSide(color: PdfColor.fromInt(0xFF00695C), width: 0.75),
                right: const pw.BorderSide(color: PdfColor.fromInt(0xFF00695C), width: 0.75),
              ),
              rowDecoration: const pw.BoxDecoration(color: PdfColors.white),
              oddRowDecoration: const pw.BoxDecoration(color: PdfColor.fromInt(0xFFF8FAFC)),
            ),
          ];
        },
        footer: (pw.Context context) => pw.Align(
          alignment: pw.Alignment.centerRight,
          child: pw.Text('Page ${context.pageNumber} of ${context.pagesCount}', style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey)),
        ),
      ),
    );

    final bytes = await pdf.save();
    await _saveAndNotify('Madrassa_Daily_Report_${dateStr}.pdf', bytes);
  }

  static Future<void> _saveAndNotify(String fileName, Uint8List bytes) async {
    try {
      // Web has no Downloads directory (getDownloadsDirectory throws, and the
      // catch below only recovers PDFs); let the browser download the file.
      if (kIsWeb) {
        await FilePicker.platform.saveFile(fileName: fileName, bytes: bytes);
        return;
      }
      String? finalFilePath;
      final bool isMobile = !kIsWeb && (Platform.isAndroid || Platform.isIOS);

      if (isMobile) {
        if (Platform.isAndroid) {
          final List<String> pathsToTry = [
            '/storage/emulated/0/Download',
            '/storage/emulated/0/Documents',
            '/sdcard/Download',
            '/sdcard/Documents',
          ];
          
          for (final pth in pathsToTry) {
            try {
              final testDir = Directory(pth);
              if (await testDir.exists()) {
                final testPath = p.join(testDir.path, fileName);
                final testFile = File(testPath);
                await testFile.writeAsBytes(bytes);
                finalFilePath = testPath;
                break; // Succeeded!
              }
            } catch (_) {
              // Write failed or directory does not exist, try next
            }
          }
          
          if (finalFilePath == null) {
            // Fallback 1: external app directory
            try {
              final extDir = await getExternalStorageDirectory();
              if (extDir != null) {
                final testPath = p.join(extDir.path, fileName);
                await File(testPath).writeAsBytes(bytes);
                finalFilePath = testPath;
              }
            } catch (_) {}
          }
          
          if (finalFilePath == null) {
            // Fallback 2: temporary directory
            final tempDir = await getTemporaryDirectory();
            final testPath = p.join(tempDir.path, fileName);
            await File(testPath).writeAsBytes(bytes);
            finalFilePath = testPath;
          }
        } else {
          // iOS
          final docDir = await getApplicationDocumentsDirectory();
          final testPath = p.join(docDir.path, fileName);
          await File(testPath).writeAsBytes(bytes);
          finalFilePath = testPath;
        }
      } else {
        // Desktop / Web
        Directory? dir;
        if (!kIsWeb && Platform.isWindows) {
          dir = Directory(p.join(Platform.environment['USERPROFILE']!, 'Downloads'));
        } else {
          dir = await getDownloadsDirectory();
        }
        if (dir != null) {
          finalFilePath = p.join(dir.path, fileName);
          await File(finalFilePath).writeAsBytes(bytes);
        }
      }

      if (finalFilePath != null) {
        // Show dialog with options to Open/Share or Close
        final context = navigatorKey.currentContext;
        if (context != null) {
          showDialog(
            context: context,
            builder: (ctx) => AlertDialog(
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
              title: Text(isMobile ? 'Report Generated ✓' : 'Report Saved ✓'),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(isMobile
                      ? 'The report has been saved to your device. You can open, view, or share it directly.'
                      : 'The report has been saved to your Downloads folder:'),
                  const SizedBox(height: 12),
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(color: ctx.adapt(SoftPalette.gray100), borderRadius: BorderRadius.circular(8)),
                    child: SelectableText(finalFilePath!,
                        style: const TextStyle(fontSize: 12, fontFamily: 'monospace')),
                  ),
                ],
              ),
              actions: [
                if (!isMobile)
                  TextButton(
                    onPressed: () {
                      Clipboard.setData(ClipboardData(text: finalFilePath!));
                      AppToast.showSnackBar(ctx, const SnackBar(content: Text('Path copied to clipboard!')));
                    },
                    child: const Text('COPY PATH'),
                  ),
                TextButton(
                  onPressed: () async {
                    final isPdf = fileName.toLowerCase().endsWith('.pdf');
                    final mime = isPdf ? 'application/pdf' : 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet';
                    if (isMobile) {
                      await Share.shareXFiles([XFile(finalFilePath!, mimeType: mime)], text: fileName);
                    } else {
                      final fileUri = Uri.file(finalFilePath!);
                      await launchUrl(fileUri, mode: LaunchMode.externalApplication);
                    }
                  },
                  child: Text(isMobile ? 'OPEN / SHARE' : 'OPEN FILE'),
                ),
                TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('CLOSE')),
              ],
            ),
          );
        }
      } else {
        // Fallback to printing or share
        final isPdf = fileName.toLowerCase().endsWith('.pdf');
        if (isPdf) {
          await Printing.sharePdf(bytes: bytes, filename: fileName);
        } else {
          final tempDir = await getTemporaryDirectory();
          final tempFile = File(p.join(tempDir.path, fileName));
          await tempFile.writeAsBytes(bytes);
          await Share.shareXFiles([XFile(tempFile.path)], text: fileName);
        }
      }
    } catch (e) {
      final isPdf = fileName.toLowerCase().endsWith('.pdf');
      if (isPdf) {
        await Printing.sharePdf(bytes: bytes, filename: fileName);
      }
    }
  }

  static dynamic _processUrduCell(String text, {required pw.TextStyle style, pw.Alignment alignment = pw.Alignment.center}) {
    final hasUrdu = RegExp(r'[\u0600-\u06FF\u0750-\u077F\uFB50-\uFDFF\uFE70-\uFEFF]').hasMatch(text);
    if (hasUrdu) {
      final reshaped = ArabicReshaper().reshape(text);
      return pw.Container(
        alignment: alignment,
        child: pw.Text(
          reshaped,
          style: _amiriFont != null ? style.copyWith(font: _amiriFont) : style,
          textDirection: pw.TextDirection.rtl,
        ),
      );
    }
    return text;
  }

  /// Section title used to separate the major blocks of the individual
  /// report (Monthly Snapshot, Academic Progress, etc). A small teal
  /// accent bar + uppercase label, with a hairline rule trailing off to
  /// the right so it reads as a proper section break rather than just
  /// another bold line of text.
  static pw.Widget _sectionHeader(String title) {
    return pw.Row(
      crossAxisAlignment: pw.CrossAxisAlignment.center,
      children: [
        pw.Container(
          width: 4,
          height: 14,
          decoration: pw.BoxDecoration(
            color: const PdfColor.fromInt(0xFF00695C),
            borderRadius: pw.BorderRadius.circular(2),
          ),
        ),
        pw.SizedBox(width: 8),
        pw.Text(
          title,
          style: pw.TextStyle(
            fontSize: 11,
            fontWeight: pw.FontWeight.bold,
            color: const PdfColor.fromInt(0xFF0F172A),
            letterSpacing: 0.6,
          ),
        ),
        pw.SizedBox(width: 10),
        pw.Expanded(
          child: pw.Container(height: 0.75, color: const PdfColor.fromInt(0xFFE2E8F0)),
        ),
      ],
    );
  }

  /// Compact KPI card used in the "Monthly Snapshot" row (Active / Present
  /// / Absent / Leave / Uniform). Colored top accent bar identifies the
  /// stat at a glance, big number for scanability, small caps label below.
  static pw.Widget _statTile(String label, String value, PdfColor accent) {
    return pw.Container(
      decoration: pw.BoxDecoration(
        color: PdfColors.white,
        borderRadius: pw.BorderRadius.circular(8),
        border: pw.Border.all(color: const PdfColor.fromInt(0xFFE2E8F0)),
      ),
      child: pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.stretch,
        children: [
          pw.Container(
            height: 3,
            decoration: pw.BoxDecoration(
              color: accent,
              borderRadius: const pw.BorderRadius.only(
                topLeft: pw.Radius.circular(8),
                topRight: pw.Radius.circular(8),
              ),
            ),
          ),
          pw.Padding(
            padding: const pw.EdgeInsets.symmetric(vertical: 7, horizontal: 6),
            child: pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.center,
              children: [
                pw.Text(
                  value,
                  style: pw.TextStyle(fontSize: 16, fontWeight: pw.FontWeight.bold, color: const PdfColor.fromInt(0xFF0F172A)),
                ),
                pw.SizedBox(height: 3),
                pw.Text(
                  label.toUpperCase(),
                  style: pw.TextStyle(fontSize: 7, fontWeight: pw.FontWeight.bold, color: accent, letterSpacing: 0.4),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  static String _extractTeacherName(Map<String, dynamic> teacher) {
    final u = (teacher['username'] ?? '').toString().trim();
    if (u.isNotEmpty) return u;
    final d = (teacher['displayName'] ?? '').toString().trim();
    if (d.isNotEmpty) return d;
    final n = (teacher['name'] ?? '').toString().trim();
    if (n.isNotEmpty) return n;
    return (teacher['id'] ?? teacher['uid'] ?? 'Teacher').toString();
  }

  // ===========================================================================
  // TEACHER MONTHLY PRESENCE & LEAVE AUDIT REPORTS
  // ===========================================================================

  static Future<void> generateTeacherMonthlyAttendancePdf({
    required String branchId,
    required String branchName,
    required int year,
    required int month,
    required Map<String, dynamic> teacher,
    required Map<String, Map<String, dynamic>> monthlyLogs,
  }) async {
    if (_amiriFont == null) {
      try {
        final amiriData = await rootBundle.load('assets/fonts/Amiri-Regular.ttf');
        _amiriFont = pw.Font.ttf(amiriData);
      } catch (_) {}
    }

    final pdf = pw.Document(
      theme: pw.ThemeData.withFont(
        base: pw.Font.helvetica(),
        bold: pw.Font.helveticaBold(),
      ),
    );

    pw.MemoryImage? logoImage;
    try {
      final logoData = await rootBundle.load('assets/logo/gmwf-1.webp');
      logoImage = pw.MemoryImage(logoData.buffer.asUint8List());
    } catch (_) {}

    final teacherId = (teacher['id'] ?? teacher['uid'] ?? teacher['username'] ?? '').toString().trim();
    final teacherName = _extractTeacherName(teacher);
    final spec = (teacher['specialization'] ?? teacher['teachingType'] ?? 'Hifz / Nazra').toString();
    final shift = (teacher['session'] ?? 'Morning').toString();
    final phone = (teacher['phone'] ?? '').toString();
    final monthName = DateFormat('MMMM yyyy').format(DateTime(year, month));
    final daysInMonth = DateTime(year, month + 1, 0).day;
    final now = DateTime.now();

    int presentDays = 0;
    int absentDays = 0;
    int leaveDays = 0;
    final List<Map<String, String>> dailyRecords = [];
    final List<Map<String, String>> leavesList = [];

    for (int day = 1; day <= daysInMonth; day++) {
      final date = DateTime(year, month, day);
      final dateKey = DateFormat('yyyy-MM-dd').format(date);
      final dayName = DateFormat('EEEE').format(date);
      final isFuture = date.isAfter(DateTime(now.year, now.month, now.day));
      final isFriday = date.weekday == DateTime.friday;

      final dayLog = monthlyLogs[dateKey];
      final entries = (dayLog?['entries'] as Map?) ?? {};
      final entry = entries[teacherId] ?? entries[teacher['username']] ?? entries[teacher['displayName']];

      String status = '-';
      String reason = '';
      String markedBy = '';

      if (entry != null && entry is Map) {
        status = (entry['status'] ?? 'present').toString().toLowerCase();
        reason = (entry['leaveReason'] ?? '').toString().trim();
        markedBy = (entry['markedBy'] ?? '').toString().trim();
      } else if (isFuture) {
        status = 'upcoming';
      } else if (isFriday) {
        status = 'weekend';
      } else {
        status = 'not recorded';
      }

      if (status == 'present') {
        presentDays++;
      } else if (status == 'absent') {
        absentDays++;
      } else if (status == 'leave') {
        leaveDays++;
        leavesList.add({
          'date': DateFormat('dd MMM yyyy').format(date),
          'day': dayName,
          'reason': reason.isNotEmpty ? reason : 'No reason specified',
          'markedBy': markedBy.isNotEmpty ? markedBy : 'Principal',
        });
      }

      dailyRecords.add({
        'date': DateFormat('dd MMM').format(date),
        'day': dayName,
        'status': status.toUpperCase(),
        'reason': status == 'leave' ? (reason.isNotEmpty ? reason : 'No reason recorded') : '',
        'markedBy': markedBy,
      });
    }

    final totalActiveDays = presentDays + absentDays + leaveDays;
    final presenceRate = totalActiveDays > 0
        ? (presentDays / totalActiveDays * 100).toStringAsFixed(1)
        : '100.0';

    final effectiveBranch = branchName.isNotEmpty ? branchName : branchId.toUpperCase();

    pdf.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.all(24),
        header: (pw.Context context) => pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            pw.Container(
              padding: const pw.EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              decoration: const pw.BoxDecoration(
                color: PdfColor.fromInt(0xFF0F766E),
                borderRadius: pw.BorderRadius.all(pw.Radius.circular(8)),
              ),
              child: pw.Row(
                mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                children: [
                  pw.Column(
                    crossAxisAlignment: pw.CrossAxisAlignment.start,
                    children: [
                      pw.Text(
                        'Gulzar Madina Madrassa',
                        style: pw.TextStyle(
                          fontSize: 18,
                          fontWeight: pw.FontWeight.bold,
                          color: PdfColors.white,
                        ),
                      ),
                      pw.SizedBox(height: 3),
                      pw.Text(
                        'Teacher Monthly Presence & Leave Audit — $monthName',
                        style: const pw.TextStyle(fontSize: 10.5, color: PdfColors.teal50),
                      ),
                      pw.SizedBox(height: 2),
                      pw.Text(
                        'Branch: $effectiveBranch',
                        style: const pw.TextStyle(fontSize: 9.5, color: PdfColors.teal100),
                      ),
                    ],
                  ),
                  if (logoImage != null)
                    pw.ClipOval(
                      child: pw.Container(
                        color: PdfColors.white,
                        width: 44,
                        height: 44,
                        child: pw.Padding(
                          padding: const pw.EdgeInsets.all(4),
                          child: pw.Image(logoImage),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            pw.SizedBox(height: 12),
          ],
        ),
        build: (pw.Context context) {
          return [
            // Teacher Profile Information Card
            pw.Container(
              padding: const pw.EdgeInsets.all(12),
              decoration: pw.BoxDecoration(
                color: const PdfColor.fromInt(0xFFF8FAFC),
                borderRadius: pw.BorderRadius.circular(8),
                border: pw.Border.all(color: const PdfColor.fromInt(0xFFE2E8F0)),
              ),
              child: pw.Row(
                mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                children: [
                  pw.Column(
                    crossAxisAlignment: pw.CrossAxisAlignment.start,
                    children: [
                      pw.Text(
                        teacherName,
                        style: pw.TextStyle(
                          fontSize: 15,
                          fontWeight: pw.FontWeight.bold,
                          color: const PdfColor.fromInt(0xFF0F172A),
                        ),
                      ),
                      pw.SizedBox(height: 3),
                      pw.Text(
                        'Specialization: $spec  •  Shift: $shift${phone.isNotEmpty ? '  •  Phone: $phone' : ''}',
                        style: const pw.TextStyle(fontSize: 10, color: PdfColor.fromInt(0xFF475569)),
                      ),
                    ],
                  ),
                  pw.Container(
                    padding: const pw.EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                    decoration: pw.BoxDecoration(
                      color: const PdfColor.fromInt(0xFF0F766E),
                      borderRadius: pw.BorderRadius.circular(6),
                    ),
                    child: pw.Text(
                      '$presenceRate% Presence',
                      style: pw.TextStyle(fontSize: 11, fontWeight: pw.FontWeight.bold, color: PdfColors.white),
                    ),
                  ),
                ],
              ),
            ),
            pw.SizedBox(height: 12),

            // Monthly Statistics Tiles
            _sectionHeader('MONTHLY PRESENCE SNAPSHOT'),
            pw.SizedBox(height: 8),
            pw.Row(
              children: [
                pw.Expanded(
                  child: _statTile('Working Days', '$totalActiveDays', const PdfColor.fromInt(0xFF3B82F6)),
                ),
                pw.SizedBox(width: 8),
                pw.Expanded(
                  child: _statTile('Present Days', '$presentDays ($presenceRate%)', const PdfColor.fromInt(0xFF10B981)),
                ),
                pw.SizedBox(width: 8),
                pw.Expanded(
                  child: _statTile('Absent Days', '$absentDays', const PdfColor.fromInt(0xFFEF4444)),
                ),
                pw.SizedBox(width: 8),
                pw.Expanded(
                  child: _statTile('Leaves Taken', '$leaveDays', const PdfColor.fromInt(0xFFF59E0B)),
                ),
              ],
            ),
            pw.SizedBox(height: 14),

            // Documented Leave Reasons Audit Block
            _sectionHeader('DOCUMENTED LEAVE AUDIT'),
            pw.SizedBox(height: 8),
            if (leavesList.isEmpty)
              pw.Container(
                width: double.infinity,
                padding: const pw.EdgeInsets.symmetric(vertical: 10, horizontal: 14),
                decoration: pw.BoxDecoration(
                  color: const PdfColor.fromInt(0xFFECFDF5),
                  borderRadius: pw.BorderRadius.circular(6),
                  border: pw.Border.all(color: const PdfColor.fromInt(0xFFA7F3D0)),
                ),
                child: pw.Row(
                  children: [
                    pw.Text('✓ ', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, color: const PdfColor.fromInt(0xFF059669), fontSize: 13)),
                    pw.Text(
                      'No leaves recorded for this teacher in $monthName. Full presence maintained.',
                      style: const pw.TextStyle(fontSize: 10, color: PdfColor.fromInt(0xFF065F46)),
                    ),
                  ],
                ),
              )
            else
              pw.Table(
                border: pw.TableBorder.all(color: const PdfColor.fromInt(0xFFFDE68A), width: 0.75),
                children: [
                  pw.TableRow(
                    decoration: const pw.BoxDecoration(color: PdfColor.fromInt(0xFFFEF3C7)),
                    children: [
                      pw.Padding(
                        padding: const pw.EdgeInsets.all(6),
                        child: pw.Text('Date', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 9.5, color: const PdfColor.fromInt(0xFF92400E))),
                      ),
                      pw.Padding(
                        padding: const pw.EdgeInsets.all(6),
                        child: pw.Text('Day', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 9.5, color: const PdfColor.fromInt(0xFF92400E))),
                      ),
                      pw.Padding(
                        padding: const pw.EdgeInsets.all(6),
                        child: pw.Text('Documented Leave Reason (Mandatory)', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 9.5, color: const PdfColor.fromInt(0xFF92400E))),
                      ),
                      pw.Padding(
                        padding: const pw.EdgeInsets.all(6),
                        child: pw.Text('Recorded By', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 9.5, color: const PdfColor.fromInt(0xFF92400E))),
                      ),
                    ],
                  ),
                  ...leavesList.map((l) => pw.TableRow(
                    decoration: const pw.BoxDecoration(color: PdfColor.fromInt(0xFFFFFBEB)),
                    children: [
                      pw.Padding(padding: const pw.EdgeInsets.all(6), child: pw.Text(l['date'] ?? '', style: pw.TextStyle(fontSize: 9, fontWeight: pw.FontWeight.bold))),
                      pw.Padding(padding: const pw.EdgeInsets.all(6), child: pw.Text(l['day'] ?? '', style: const pw.TextStyle(fontSize: 9))),
                      pw.Padding(padding: const pw.EdgeInsets.all(6), child: pw.Text(l['reason'] ?? '', style: pw.TextStyle(fontSize: 9, fontWeight: pw.FontWeight.bold, color: const PdfColor.fromInt(0xFFB45309)))),
                      pw.Padding(padding: const pw.EdgeInsets.all(6), child: pw.Text(l['markedBy'] ?? '', style: const pw.TextStyle(fontSize: 9))),
                    ],
                  )),
                ],
              ),
            pw.SizedBox(height: 14),

            // Daily Presence Register Table
            _sectionHeader('DAILY PRESENCE ROLL ($monthName)'),
            pw.SizedBox(height: 8),
            pw.Table(
              border: pw.TableBorder.all(color: const PdfColor.fromInt(0xFFE2E8F0), width: 0.5),
              columnWidths: {
                0: const pw.FixedColumnWidth(48),
                1: const pw.FixedColumnWidth(55),
                2: const pw.FixedColumnWidth(65),
                3: const pw.FlexColumnWidth(3),
                4: const pw.FixedColumnWidth(70),
              },
              children: [
                pw.TableRow(
                  decoration: const pw.BoxDecoration(color: PdfColor.fromInt(0xFF0F766E)),
                  children: [
                    pw.Padding(padding: const pw.EdgeInsets.all(5), child: pw.Text('Date', style: pw.TextStyle(color: PdfColors.white, fontWeight: pw.FontWeight.bold, fontSize: 8.5), textAlign: pw.TextAlign.center)),
                    pw.Padding(padding: const pw.EdgeInsets.all(5), child: pw.Text('Day', style: pw.TextStyle(color: PdfColors.white, fontWeight: pw.FontWeight.bold, fontSize: 8.5))),
                    pw.Padding(padding: const pw.EdgeInsets.all(5), child: pw.Text('Status', style: pw.TextStyle(color: PdfColors.white, fontWeight: pw.FontWeight.bold, fontSize: 8.5), textAlign: pw.TextAlign.center)),
                    pw.Padding(padding: const pw.EdgeInsets.all(5), child: pw.Text('Leave Reason / Attendance Notes', style: pw.TextStyle(color: PdfColors.white, fontWeight: pw.FontWeight.bold, fontSize: 8.5))),
                    pw.Padding(padding: const pw.EdgeInsets.all(5), child: pw.Text('Recorded By', style: pw.TextStyle(color: PdfColors.white, fontWeight: pw.FontWeight.bold, fontSize: 8.5))),
                  ],
                ),
                ...dailyRecords.map((r) {
                  final st = r['status'] ?? '';
                  PdfColor statusColor = const PdfColor.fromInt(0xFF64748B);
                  PdfColor rowBg = PdfColors.white;

                  if (st == 'PRESENT') {
                    statusColor = const PdfColor.fromInt(0xFF10B981);
                  } else if (st == 'ABSENT') {
                    statusColor = const PdfColor.fromInt(0xFFEF4444);
                    rowBg = const PdfColor.fromInt(0xFFFEF2F2);
                  } else if (st == 'LEAVE') {
                    statusColor = const PdfColor.fromInt(0xFFF59E0B);
                    rowBg = const PdfColor.fromInt(0xFFFFFBEB);
                  } else if (st == 'WEEKEND') {
                    statusColor = const PdfColor.fromInt(0xFF94A3B8);
                    rowBg = const PdfColor.fromInt(0xFFF8FAFC);
                  }

                  return pw.TableRow(
                    decoration: pw.BoxDecoration(color: rowBg),
                    children: [
                      pw.Padding(padding: const pw.EdgeInsets.symmetric(vertical: 4, horizontal: 4), child: pw.Text(r['date'] ?? '', style: const pw.TextStyle(fontSize: 8), textAlign: pw.TextAlign.center)),
                      pw.Padding(padding: const pw.EdgeInsets.symmetric(vertical: 4, horizontal: 4), child: pw.Text(r['day'] ?? '', style: const pw.TextStyle(fontSize: 8))),
                      pw.Padding(
                        padding: const pw.EdgeInsets.symmetric(vertical: 4, horizontal: 4),
                        child: pw.Text(
                          st,
                          style: pw.TextStyle(fontSize: 8, fontWeight: pw.FontWeight.bold, color: statusColor),
                          textAlign: pw.TextAlign.center,
                        ),
                      ),
                      pw.Padding(
                        padding: const pw.EdgeInsets.symmetric(vertical: 4, horizontal: 4),
                        child: pw.Text(
                          r['reason'] ?? '',
                          style: pw.TextStyle(
                            fontSize: 8,
                            fontWeight: st == 'LEAVE' ? pw.FontWeight.bold : pw.FontWeight.normal,
                            color: st == 'LEAVE' ? const PdfColor.fromInt(0xFFB45309) : const PdfColor.fromInt(0xFF475569),
                          ),
                        ),
                      ),
                      pw.Padding(padding: const pw.EdgeInsets.symmetric(vertical: 4, horizontal: 4), child: pw.Text(r['markedBy'] ?? '', style: const pw.TextStyle(fontSize: 8))),
                    ],
                  );
                }),
              ],
            ),
            pw.SizedBox(height: 24),

            // Signatures block
            pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
              children: [
                pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.center,
                  children: [
                    pw.Container(width: 140, height: 1, color: const PdfColor.fromInt(0xFFCBD5E1)),
                    pw.SizedBox(height: 4),
                    pw.Text('Teacher Signature', style: const pw.TextStyle(fontSize: 9, color: PdfColor.fromInt(0xFF64748B))),
                  ],
                ),
                pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.center,
                  children: [
                    pw.Container(width: 140, height: 1, color: const PdfColor.fromInt(0xFFCBD5E1)),
                    pw.SizedBox(height: 4),
                    pw.Text('Principal Stamp & Signature', style: const pw.TextStyle(fontSize: 9, color: PdfColor.fromInt(0xFF64748B))),
                  ],
                ),
              ],
            ),
          ];
        },
        footer: (pw.Context context) => pw.Align(
          alignment: pw.Alignment.centerRight,
          child: pw.Text(
            'Page ${context.pageNumber} of ${context.pagesCount} • Generated on ${DateFormat('dd-MM-yyyy HH:mm').format(DateTime.now())}',
            style: const pw.TextStyle(fontSize: 7.5, color: PdfColors.grey),
          ),
        ),
      ),
    );

    final cleanName = teacherName.replaceAll(RegExp(r'[^\w\s]+'), '').replaceAll(' ', '_');
    final fileName = 'Teacher_${cleanName}_Presence_${DateFormat('MMM_yyyy').format(DateTime(year, month))}.pdf';
    final bytes = await pdf.save();
    await _saveAndNotify(fileName, bytes);
  }

  static Future<void> exportTeacherMonthlyAttendanceExcel({
    required String branchId,
    required String branchName,
    required int year,
    required int month,
    required Map<String, dynamic> teacher,
    required Map<String, Map<String, dynamic>> monthlyLogs,
  }) async {
    final excel = Excel.createExcel();
    final sheetName = 'Monthly Presence';
    excel.rename('Sheet1', sheetName);
    final Sheet sheet = excel[sheetName];
    excel.setDefaultSheet(sheetName);

    final teacherId = (teacher['id'] ?? teacher['uid'] ?? teacher['username'] ?? '').toString().trim();
    final teacherName = _extractTeacherName(teacher);
    final spec = (teacher['specialization'] ?? teacher['teachingType'] ?? 'Hifz / Nazra').toString();
    final shift = (teacher['session'] ?? 'Morning').toString();
    final phone = (teacher['phone'] ?? '').toString();
    final monthName = DateFormat('MMMM yyyy').format(DateTime(year, month));
    final daysInMonth = DateTime(year, month + 1, 0).day;
    final now = DateTime.now();
    final effectiveBranch = branchName.isNotEmpty ? branchName : branchId.toUpperCase();

    // Column widths
    sheet.setColumnWidth(0, 14);
    sheet.setColumnWidth(1, 14);
    sheet.setColumnWidth(2, 14);
    sheet.setColumnWidth(3, 35);
    sheet.setColumnWidth(4, 14);
    sheet.setColumnWidth(5, 18);
    sheet.setColumnWidth(6, 22);

    // Header Title
    sheet.cell(CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: 0)).value = TextCellValue('Gulzar Madina Madrassa - Faculty Monthly Presence & Leave Audit');
    sheet.cell(CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: 1)).value = TextCellValue('Branch: $effectiveBranch | Month: $monthName');
    sheet.cell(CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: 2)).value = TextCellValue('Teacher: $teacherName | Spec: $spec | Shift: $shift | Phone: $phone');

    // KPI Summary Header
    int presentDays = 0;
    int absentDays = 0;
    int leaveDays = 0;
    final List<Map<String, String>> dailyRecords = [];
    final List<Map<String, String>> leavesList = [];

    for (int day = 1; day <= daysInMonth; day++) {
      final date = DateTime(year, month, day);
      final dateKey = DateFormat('yyyy-MM-dd').format(date);
      final dayName = DateFormat('EEEE').format(date);
      final isFuture = date.isAfter(DateTime(now.year, now.month, now.day));
      final isFriday = date.weekday == DateTime.friday;

      final dayLog = monthlyLogs[dateKey];
      final entries = (dayLog?['entries'] as Map?) ?? {};
      final entry = entries[teacherId] ?? entries[teacher['username']] ?? entries[teacher['displayName']];

      String status = '-';
      String reason = '';
      String markedBy = '';
      String markedAt = '';

      if (entry != null && entry is Map) {
        status = (entry['status'] ?? 'present').toString().toLowerCase();
        reason = (entry['leaveReason'] ?? '').toString().trim();
        markedBy = (entry['markedBy'] ?? '').toString().trim();
        markedAt = (entry['markedAt'] ?? '').toString().trim();
      } else if (isFuture) {
        status = 'upcoming';
      } else if (isFriday) {
        status = 'weekend';
      } else {
        status = 'not recorded';
      }

      if (status == 'present') {
        presentDays++;
      } else if (status == 'absent') {
        absentDays++;
      } else if (status == 'leave') {
        leaveDays++;
        leavesList.add({
          'date': dateKey,
          'day': dayName,
          'reason': reason.isNotEmpty ? reason : 'No reason recorded',
          'markedBy': markedBy,
          'markedAt': markedAt,
        });
      }

      dailyRecords.add({
        'date': dateKey,
        'day': dayName,
        'status': status.toUpperCase(),
        'reason': status == 'leave' ? (reason.isNotEmpty ? reason : 'No reason recorded') : '',
        'shift': shift,
        'markedBy': markedBy,
        'markedAt': markedAt,
      });
    }

    final totalActiveDays = presentDays + absentDays + leaveDays;
    final presenceRate = totalActiveDays > 0
        ? (presentDays / totalActiveDays * 100).toStringAsFixed(1)
        : '100.0';

    sheet.cell(CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: 4)).value = TextCellValue('Summary:');
    sheet.cell(CellIndex.indexByColumnRow(columnIndex: 1, rowIndex: 4)).value = TextCellValue('Working Days: $totalActiveDays');
    sheet.cell(CellIndex.indexByColumnRow(columnIndex: 2, rowIndex: 4)).value = TextCellValue('Present: $presentDays ($presenceRate%)');
    sheet.cell(CellIndex.indexByColumnRow(columnIndex: 3, rowIndex: 4)).value = TextCellValue('Absent: $absentDays');
    sheet.cell(CellIndex.indexByColumnRow(columnIndex: 4, rowIndex: 4)).value = TextCellValue('Leaves: $leaveDays');

    // Headers
    final headers = ['Date', 'Day', 'Status', 'Documented Leave Reason (Mandatory)', 'Shift', 'Recorded By', 'Timestamp'];
    for (int col = 0; col < headers.length; col++) {
      sheet.cell(CellIndex.indexByColumnRow(columnIndex: col, rowIndex: 6)).value = TextCellValue(headers[col]);
    }

    int rowIndex = 7;
    for (final r in dailyRecords) {
      sheet.cell(CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: rowIndex)).value = TextCellValue(r['date'] ?? '');
      sheet.cell(CellIndex.indexByColumnRow(columnIndex: 1, rowIndex: rowIndex)).value = TextCellValue(r['day'] ?? '');
      sheet.cell(CellIndex.indexByColumnRow(columnIndex: 2, rowIndex: rowIndex)).value = TextCellValue(r['status'] ?? '');
      sheet.cell(CellIndex.indexByColumnRow(columnIndex: 3, rowIndex: rowIndex)).value = TextCellValue(r['reason'] ?? '');
      sheet.cell(CellIndex.indexByColumnRow(columnIndex: 4, rowIndex: rowIndex)).value = TextCellValue(r['shift'] ?? '');
      sheet.cell(CellIndex.indexByColumnRow(columnIndex: 5, rowIndex: rowIndex)).value = TextCellValue(r['markedBy'] ?? '');
      sheet.cell(CellIndex.indexByColumnRow(columnIndex: 6, rowIndex: rowIndex)).value = TextCellValue(r['markedAt'] ?? '');
      rowIndex++;
    }

    // Sheet 2: Leaves Audit
    final Sheet leavesSheet = excel['Leaves Audit'];
    leavesSheet.setColumnWidth(0, 14);
    leavesSheet.setColumnWidth(1, 14);
    leavesSheet.setColumnWidth(2, 22);
    leavesSheet.setColumnWidth(3, 40);
    leavesSheet.setColumnWidth(4, 18);
    leavesSheet.setColumnWidth(5, 22);

    leavesSheet.cell(CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: 0)).value = TextCellValue('Gulzar Madina Madrassa - Documented Leave Reasons Audit');
    leavesSheet.cell(CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: 1)).value = TextCellValue('Teacher: $teacherName ($effectiveBranch) - $monthName');

    final leaveHeaders = ['Date', 'Day', 'Teacher Name', 'Documented Leave Reason (Mandatory)', 'Recorded By', 'Timestamp'];
    for (int col = 0; col < leaveHeaders.length; col++) {
      leavesSheet.cell(CellIndex.indexByColumnRow(columnIndex: col, rowIndex: 3)).value = TextCellValue(leaveHeaders[col]);
    }

    int lRow = 4;
    if (leavesList.isEmpty) {
      leavesSheet.cell(CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: lRow)).value = TextCellValue('No leaves recorded in $monthName.');
    } else {
      for (final l in leavesList) {
        leavesSheet.cell(CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: lRow)).value = TextCellValue(l['date'] ?? '');
        leavesSheet.cell(CellIndex.indexByColumnRow(columnIndex: 1, rowIndex: lRow)).value = TextCellValue(l['day'] ?? '');
        leavesSheet.cell(CellIndex.indexByColumnRow(columnIndex: 2, rowIndex: lRow)).value = TextCellValue(teacherName);
        leavesSheet.cell(CellIndex.indexByColumnRow(columnIndex: 3, rowIndex: lRow)).value = TextCellValue(l['reason'] ?? '');
        leavesSheet.cell(CellIndex.indexByColumnRow(columnIndex: 4, rowIndex: lRow)).value = TextCellValue(l['markedBy'] ?? '');
        leavesSheet.cell(CellIndex.indexByColumnRow(columnIndex: 5, rowIndex: lRow)).value = TextCellValue(l['markedAt'] ?? '');
        lRow++;
      }
    }

    final fileBytes = excel.save();
    if (fileBytes != null) {
      final cleanName = teacherName.replaceAll(RegExp(r'[^\w\s]+'), '').replaceAll(' ', '_');
      final fileName = 'Teacher_${cleanName}_Presence_${DateFormat('MMM_yyyy').format(DateTime(year, month))}.xlsx';
      await _saveAndNotify(fileName, Uint8List.fromList(fileBytes));
    }
  }

  static Future<void> generateAllTeachersMonthlyAttendancePdf({
    required String branchId,
    required String branchName,
    required int year,
    required int month,
    required List<Map<String, dynamic>> teachers,
    required Map<String, Map<String, dynamic>> monthlyLogs,
  }) async {
    if (_amiriFont == null) {
      try {
        final amiriData = await rootBundle.load('assets/fonts/Amiri-Regular.ttf');
        _amiriFont = pw.Font.ttf(amiriData);
      } catch (_) {}
    }

    final pdf = pw.Document(
      theme: pw.ThemeData.withFont(
        base: pw.Font.helvetica(),
        bold: pw.Font.helveticaBold(),
      ),
    );

    pw.MemoryImage? logoImage;
    try {
      final logoData = await rootBundle.load('assets/logo/gmwf-1.webp');
      logoImage = pw.MemoryImage(logoData.buffer.asUint8List());
    } catch (_) {}

    final monthName = DateFormat('MMMM yyyy').format(DateTime(year, month));
    final daysInMonth = DateTime(year, month + 1, 0).day;
    final effectiveBranch = branchName.isNotEmpty ? branchName : branchId.toUpperCase();

    final List<Map<String, dynamic>> teacherStats = [];
    final List<Map<String, String>> allLeavesList = [];

    for (final teacher in teachers) {
      final teacherId = (teacher['id'] ?? teacher['uid'] ?? teacher['username'] ?? '').toString().trim();
      final teacherName = _extractTeacherName(teacher);
      final spec = (teacher['specialization'] ?? teacher['teachingType'] ?? 'Hifz / Nazra').toString();
      final shift = (teacher['session'] ?? 'Morning').toString();

      int presentDays = 0;
      int absentDays = 0;
      int leaveDays = 0;
      final List<String> leaveReasons = [];

      for (int day = 1; day <= daysInMonth; day++) {
        final date = DateTime(year, month, day);
        final dateKey = DateFormat('yyyy-MM-dd').format(date);
        final dayName = DateFormat('EEEE').format(date);
        final dayLog = monthlyLogs[dateKey];
        final entries = (dayLog?['entries'] as Map?) ?? {};
        final entry = entries[teacherId] ?? entries[teacher['username']] ?? entries[teacher['displayName']];

        if (entry != null && entry is Map) {
          final status = (entry['status'] ?? 'present').toString().toLowerCase();
          final reason = (entry['leaveReason'] ?? '').toString().trim();
          final markedBy = (entry['markedBy'] ?? '').toString().trim();

          if (status == 'present') {
            presentDays++;
          } else if (status == 'absent') {
            absentDays++;
          } else if (status == 'leave') {
            leaveDays++;
            final effectiveReason = reason.isNotEmpty ? reason : 'No reason recorded';
            leaveReasons.add('${DateFormat('dd MMM').format(date)}: $effectiveReason');
            allLeavesList.add({
              'teacher': teacherName,
              'date': DateFormat('dd MMM yyyy').format(date),
              'day': dayName,
              'reason': effectiveReason,
              'markedBy': markedBy.isNotEmpty ? markedBy : 'Principal',
            });
          }
        }
      }

      final active = presentDays + absentDays + leaveDays;
      final rate = active > 0 ? (presentDays / active * 100).toStringAsFixed(1) : '100.0';

      teacherStats.add({
        'name': teacherName,
        'spec': spec,
        'shift': shift,
        'workingDays': active,
        'present': presentDays,
        'absent': absentDays,
        'leave': leaveDays,
        'rate': rate,
        'reasons': leaveReasons.join(', '),
      });
    }

    pdf.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4.landscape,
        margin: const pw.EdgeInsets.all(24),
        header: (pw.Context context) => pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            pw.Container(
              padding: const pw.EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              decoration: const pw.BoxDecoration(
                color: PdfColor.fromInt(0xFF0F766E),
                borderRadius: pw.BorderRadius.all(pw.Radius.circular(8)),
              ),
              child: pw.Row(
                mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                children: [
                  pw.Column(
                    crossAxisAlignment: pw.CrossAxisAlignment.start,
                    children: [
                      pw.Text(
                        'Gulzar Madina Madrassa — All Faculty Monthly Presence & Leave Audit',
                        style: pw.TextStyle(
                          fontSize: 16,
                          fontWeight: pw.FontWeight.bold,
                          color: PdfColors.white,
                        ),
                      ),
                      pw.SizedBox(height: 2),
                      pw.Text(
                        'Branch: $effectiveBranch  •  Month: $monthName  •  Total Faculty: ${teachers.length}',
                        style: const pw.TextStyle(fontSize: 10, color: PdfColors.teal50),
                      ),
                    ],
                  ),
                  if (logoImage != null)
                    pw.ClipOval(
                      child: pw.Container(
                        color: PdfColors.white,
                        width: 38,
                        height: 38,
                        child: pw.Padding(
                          padding: const pw.EdgeInsets.all(3),
                          child: pw.Image(logoImage),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            pw.SizedBox(height: 10),
          ],
        ),
        build: (pw.Context context) {
          return [
            _sectionHeader('FACULTY MONTHLY PRESENCE MATRIX'),
            pw.SizedBox(height: 8),
            pw.Table(
              border: pw.TableBorder.all(color: const PdfColor.fromInt(0xFFE2E8F0), width: 0.5),
              columnWidths: {
                0: const pw.FixedColumnWidth(28),
                1: const pw.FixedColumnWidth(120),
                2: const pw.FixedColumnWidth(70),
                3: const pw.FixedColumnWidth(60),
                4: const pw.FixedColumnWidth(55),
                5: const pw.FixedColumnWidth(50),
                6: const pw.FixedColumnWidth(50),
                7: const pw.FixedColumnWidth(50),
                8: const pw.FixedColumnWidth(55),
                9: const pw.FlexColumnWidth(3),
              },
              children: [
                pw.TableRow(
                  decoration: const pw.BoxDecoration(color: PdfColor.fromInt(0xFF0F766E)),
                  children: [
                    pw.Padding(padding: const pw.EdgeInsets.all(5), child: pw.Text('#', style: pw.TextStyle(color: PdfColors.white, fontWeight: pw.FontWeight.bold, fontSize: 8), textAlign: pw.TextAlign.center)),
                    pw.Padding(padding: const pw.EdgeInsets.all(5), child: pw.Text('Teacher Name', style: pw.TextStyle(color: PdfColors.white, fontWeight: pw.FontWeight.bold, fontSize: 8))),
                    pw.Padding(padding: const pw.EdgeInsets.all(5), child: pw.Text('Spec', style: pw.TextStyle(color: PdfColors.white, fontWeight: pw.FontWeight.bold, fontSize: 8))),
                    pw.Padding(padding: const pw.EdgeInsets.all(5), child: pw.Text('Shift', style: pw.TextStyle(color: PdfColors.white, fontWeight: pw.FontWeight.bold, fontSize: 8))),
                    pw.Padding(padding: const pw.EdgeInsets.all(5), child: pw.Text('Work Days', style: pw.TextStyle(color: PdfColors.white, fontWeight: pw.FontWeight.bold, fontSize: 8), textAlign: pw.TextAlign.center)),
                    pw.Padding(padding: const pw.EdgeInsets.all(5), child: pw.Text('Present', style: pw.TextStyle(color: PdfColors.white, fontWeight: pw.FontWeight.bold, fontSize: 8), textAlign: pw.TextAlign.center)),
                    pw.Padding(padding: const pw.EdgeInsets.all(5), child: pw.Text('Absent', style: pw.TextStyle(color: PdfColors.white, fontWeight: pw.FontWeight.bold, fontSize: 8), textAlign: pw.TextAlign.center)),
                    pw.Padding(padding: const pw.EdgeInsets.all(5), child: pw.Text('Leave', style: pw.TextStyle(color: PdfColors.white, fontWeight: pw.FontWeight.bold, fontSize: 8), textAlign: pw.TextAlign.center)),
                    pw.Padding(padding: const pw.EdgeInsets.all(5), child: pw.Text('Presence %', style: pw.TextStyle(color: PdfColors.white, fontWeight: pw.FontWeight.bold, fontSize: 8), textAlign: pw.TextAlign.center)),
                    pw.Padding(padding: const pw.EdgeInsets.all(5), child: pw.Text('Documented Leave Reasons (Mandatory)', style: pw.TextStyle(color: PdfColors.white, fontWeight: pw.FontWeight.bold, fontSize: 8))),
                  ],
                ),
                ...teacherStats.asMap().entries.map((entry) {
                  final idx = entry.key;
                  final t = entry.value;
                  final hasLeaves = (t['leave'] as int) > 0;
                  final rowBg = hasLeaves ? const PdfColor.fromInt(0xFFFFFBEB) : (idx % 2 == 1 ? const PdfColor.fromInt(0xFFF8FAFC) : PdfColors.white);

                  return pw.TableRow(
                    decoration: pw.BoxDecoration(color: rowBg),
                    children: [
                      pw.Padding(padding: const pw.EdgeInsets.all(4), child: pw.Text('${idx + 1}', style: const pw.TextStyle(fontSize: 8), textAlign: pw.TextAlign.center)),
                      pw.Padding(padding: const pw.EdgeInsets.all(4), child: pw.Text(t['name'] ?? '', style: pw.TextStyle(fontSize: 8, fontWeight: pw.FontWeight.bold))),
                      pw.Padding(padding: const pw.EdgeInsets.all(4), child: pw.Text(t['spec'] ?? '', style: const pw.TextStyle(fontSize: 8))),
                      pw.Padding(padding: const pw.EdgeInsets.all(4), child: pw.Text(t['shift'] ?? '', style: const pw.TextStyle(fontSize: 8))),
                      pw.Padding(padding: const pw.EdgeInsets.all(4), child: pw.Text('${t['workingDays']}', style: const pw.TextStyle(fontSize: 8), textAlign: pw.TextAlign.center)),
                      pw.Padding(padding: const pw.EdgeInsets.all(4), child: pw.Text('${t['present']}', style: pw.TextStyle(fontSize: 8, fontWeight: pw.FontWeight.bold, color: const PdfColor.fromInt(0xFF10B981)), textAlign: pw.TextAlign.center)),
                      pw.Padding(padding: const pw.EdgeInsets.all(4), child: pw.Text('${t['absent']}', style: pw.TextStyle(fontSize: 8, fontWeight: pw.FontWeight.bold, color: const PdfColor.fromInt(0xFFEF4444)), textAlign: pw.TextAlign.center)),
                      pw.Padding(padding: const pw.EdgeInsets.all(4), child: pw.Text('${t['leave']}', style: pw.TextStyle(fontSize: 8, fontWeight: pw.FontWeight.bold, color: const PdfColor.fromInt(0xFFF59E0B)), textAlign: pw.TextAlign.center)),
                      pw.Padding(padding: const pw.EdgeInsets.all(4), child: pw.Text('${t['rate']}%', style: pw.TextStyle(fontSize: 8, fontWeight: pw.FontWeight.bold), textAlign: pw.TextAlign.center)),
                      pw.Padding(
                        padding: const pw.EdgeInsets.all(4),
                        child: pw.Text(
                          (t['reasons'] as String).isEmpty ? '—' : t['reasons'],
                          style: pw.TextStyle(
                            fontSize: 7.5,
                            color: hasLeaves ? const PdfColor.fromInt(0xFFB45309) : const PdfColor.fromInt(0xFF64748B),
                            fontWeight: hasLeaves ? pw.FontWeight.bold : pw.FontWeight.normal,
                          ),
                        ),
                      ),
                    ],
                  );
                }),
              ],
            ),
            pw.SizedBox(height: 14),

            if (allLeavesList.isNotEmpty) ...[
              _sectionHeader('ALL FACULTY DOCUMENTED LEAVES AUDIT ($monthName)'),
              pw.SizedBox(height: 8),
              pw.Table(
                border: pw.TableBorder.all(color: const PdfColor.fromInt(0xFFFDE68A), width: 0.75),
                children: [
                  pw.TableRow(
                    decoration: const pw.BoxDecoration(color: PdfColor.fromInt(0xFFFEF3C7)),
                    children: [
                      pw.Padding(padding: const pw.EdgeInsets.all(5), child: pw.Text('Date', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 8.5, color: const PdfColor.fromInt(0xFF92400E)))),
                      pw.Padding(padding: const pw.EdgeInsets.all(5), child: pw.Text('Day', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 8.5, color: const PdfColor.fromInt(0xFF92400E)))),
                      pw.Padding(padding: const pw.EdgeInsets.all(5), child: pw.Text('Teacher Name', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 8.5, color: const PdfColor.fromInt(0xFF92400E)))),
                      pw.Padding(padding: const pw.EdgeInsets.all(5), child: pw.Text('Documented Leave Reason (Mandatory)', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 8.5, color: const PdfColor.fromInt(0xFF92400E)))),
                      pw.Padding(padding: const pw.EdgeInsets.all(5), child: pw.Text('Recorded By', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 8.5, color: const PdfColor.fromInt(0xFF92400E)))),
                    ],
                  ),
                  ...allLeavesList.map((l) => pw.TableRow(
                    decoration: const pw.BoxDecoration(color: PdfColor.fromInt(0xFFFFFBEB)),
                    children: [
                      pw.Padding(padding: const pw.EdgeInsets.all(4), child: pw.Text(l['date'] ?? '', style: const pw.TextStyle(fontSize: 8))),
                      pw.Padding(padding: const pw.EdgeInsets.all(4), child: pw.Text(l['day'] ?? '', style: const pw.TextStyle(fontSize: 8))),
                      pw.Padding(padding: const pw.EdgeInsets.all(4), child: pw.Text(l['teacher'] ?? '', style: pw.TextStyle(fontSize: 8, fontWeight: pw.FontWeight.bold))),
                      pw.Padding(padding: const pw.EdgeInsets.all(4), child: pw.Text(l['reason'] ?? '', style: pw.TextStyle(fontSize: 8, fontWeight: pw.FontWeight.bold, color: const PdfColor.fromInt(0xFFB45309)))),
                      pw.Padding(padding: const pw.EdgeInsets.all(4), child: pw.Text(l['markedBy'] ?? '', style: const pw.TextStyle(fontSize: 8))),
                    ],
                  )),
                ],
              ),
              pw.SizedBox(height: 16),
            ],

            // Signatures block
            pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
              children: [
                pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.center,
                  children: [
                    pw.Container(width: 160, height: 1, color: const PdfColor.fromInt(0xFFCBD5E1)),
                    pw.SizedBox(height: 4),
                    pw.Text('Madrassa Nazim Signature', style: const pw.TextStyle(fontSize: 8.5, color: PdfColor.fromInt(0xFF64748B))),
                  ],
                ),
                pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.center,
                  children: [
                    pw.Container(width: 160, height: 1, color: const PdfColor.fromInt(0xFFCBD5E1)),
                    pw.SizedBox(height: 4),
                    pw.Text('Principal Stamp & Signature', style: const pw.TextStyle(fontSize: 8.5, color: PdfColor.fromInt(0xFF64748B))),
                  ],
                ),
              ],
            ),
          ];
        },
        footer: (pw.Context context) => pw.Align(
          alignment: pw.Alignment.centerRight,
          child: pw.Text(
            'Page ${context.pageNumber} of ${context.pagesCount} • Generated on ${DateFormat('dd-MM-yyyy HH:mm').format(DateTime.now())}',
            style: const pw.TextStyle(fontSize: 7.5, color: PdfColors.grey),
          ),
        ),
      ),
    );

    final fileName = 'All_Faculty_Presence_${branchId.toUpperCase()}_${DateFormat('MMM_yyyy').format(DateTime(year, month))}.pdf';
    final bytes = await pdf.save();
    await _saveAndNotify(fileName, bytes);
  }

  static Future<void> exportAllTeachersMonthlyAttendanceExcel({
    required String branchId,
    required String branchName,
    required int year,
    required int month,
    required List<Map<String, dynamic>> teachers,
    required Map<String, Map<String, dynamic>> monthlyLogs,
  }) async {
    final excel = Excel.createExcel();
    final sheetName = 'Faculty Summary';
    excel.rename('Sheet1', sheetName);
    final Sheet sheet = excel[sheetName];
    excel.setDefaultSheet(sheetName);

    final monthName = DateFormat('MMMM yyyy').format(DateTime(year, month));
    final daysInMonth = DateTime(year, month + 1, 0).day;
    final effectiveBranch = branchName.isNotEmpty ? branchName : branchId.toUpperCase();

    // Column Widths
    sheet.setColumnWidth(0, 6);
    sheet.setColumnWidth(1, 24);
    sheet.setColumnWidth(2, 14);
    sheet.setColumnWidth(3, 14);
    sheet.setColumnWidth(4, 12);
    sheet.setColumnWidth(5, 12);
    sheet.setColumnWidth(6, 12);
    sheet.setColumnWidth(7, 12);
    sheet.setColumnWidth(8, 14);
    sheet.setColumnWidth(9, 45);

    sheet.cell(CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: 0)).value = TextCellValue('Gulzar Madina Madrassa - All Faculty Monthly Presence & Leave Audit');
    sheet.cell(CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: 1)).value = TextCellValue('Branch: $effectiveBranch | Month: $monthName | Total Faculty: ${teachers.length}');

    final headers = ['#', 'Teacher Name', 'Specialization', 'Shift', 'Work Days', 'Present', 'Absent', 'Leave', 'Presence %', 'Documented Leave Reasons (Mandatory)'];
    for (int col = 0; col < headers.length; col++) {
      sheet.cell(CellIndex.indexByColumnRow(columnIndex: col, rowIndex: 3)).value = TextCellValue(headers[col]);
    }

    final List<Map<String, String>> allLeavesList = [];
    int rowIndex = 4;

    for (int i = 0; i < teachers.length; i++) {
      final teacher = teachers[i];
      final teacherId = (teacher['id'] ?? teacher['uid'] ?? teacher['username'] ?? '').toString().trim();
      final teacherName = _extractTeacherName(teacher);
      final spec = (teacher['specialization'] ?? teacher['teachingType'] ?? 'Hifz / Nazra').toString();
      final shift = (teacher['session'] ?? 'Morning').toString();

      int presentDays = 0;
      int absentDays = 0;
      int leaveDays = 0;
      final List<String> leaveReasons = [];

      for (int day = 1; day <= daysInMonth; day++) {
        final date = DateTime(year, month, day);
        final dateKey = DateFormat('yyyy-MM-dd').format(date);
        final dayName = DateFormat('EEEE').format(date);
        final dayLog = monthlyLogs[dateKey];
        final entries = (dayLog?['entries'] as Map?) ?? {};
        final entry = entries[teacherId] ?? entries[teacher['username']] ?? entries[teacher['displayName']];

        if (entry != null && entry is Map) {
          final status = (entry['status'] ?? 'present').toString().toLowerCase();
          final reason = (entry['leaveReason'] ?? '').toString().trim();
          final markedBy = (entry['markedBy'] ?? '').toString().trim();

          if (status == 'present') {
            presentDays++;
          } else if (status == 'absent') {
            absentDays++;
          } else if (status == 'leave') {
            leaveDays++;
            final effectiveReason = reason.isNotEmpty ? reason : 'No reason recorded';
            leaveReasons.add('${DateFormat('dd MMM').format(date)}: $effectiveReason');
            allLeavesList.add({
              'teacher': teacherName,
              'date': dateKey,
              'day': dayName,
              'reason': effectiveReason,
              'markedBy': markedBy,
            });
          }
        }
      }

      final active = presentDays + absentDays + leaveDays;
      final rate = active > 0 ? (presentDays / active * 100).toStringAsFixed(1) : '100.0';

      sheet.cell(CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: rowIndex)).value = TextCellValue('${i + 1}');
      sheet.cell(CellIndex.indexByColumnRow(columnIndex: 1, rowIndex: rowIndex)).value = TextCellValue(teacherName);
      sheet.cell(CellIndex.indexByColumnRow(columnIndex: 2, rowIndex: rowIndex)).value = TextCellValue(spec);
      sheet.cell(CellIndex.indexByColumnRow(columnIndex: 3, rowIndex: rowIndex)).value = TextCellValue(shift);
      sheet.cell(CellIndex.indexByColumnRow(columnIndex: 4, rowIndex: rowIndex)).value = TextCellValue('$active');
      sheet.cell(CellIndex.indexByColumnRow(columnIndex: 5, rowIndex: rowIndex)).value = TextCellValue('$presentDays');
      sheet.cell(CellIndex.indexByColumnRow(columnIndex: 6, rowIndex: rowIndex)).value = TextCellValue('$absentDays');
      sheet.cell(CellIndex.indexByColumnRow(columnIndex: 7, rowIndex: rowIndex)).value = TextCellValue('$leaveDays');
      sheet.cell(CellIndex.indexByColumnRow(columnIndex: 8, rowIndex: rowIndex)).value = TextCellValue('$rate%');
      sheet.cell(CellIndex.indexByColumnRow(columnIndex: 9, rowIndex: rowIndex)).value = TextCellValue(leaveReasons.join('; '));
      rowIndex++;
    }

    // Sheet 2: All Leaves Log
    final Sheet leavesSheet = excel['Leaves Log'];
    leavesSheet.setColumnWidth(0, 14);
    leavesSheet.setColumnWidth(1, 14);
    leavesSheet.setColumnWidth(2, 24);
    leavesSheet.setColumnWidth(3, 42);
    leavesSheet.setColumnWidth(4, 18);

    leavesSheet.cell(CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: 0)).value = TextCellValue('Gulzar Madina Madrassa - All Leaves Audit Log');
    leavesSheet.cell(CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: 1)).value = TextCellValue('Branch: $effectiveBranch | Month: $monthName');

    final lHeaders = ['Date', 'Day', 'Teacher Name', 'Documented Leave Reason (Mandatory)', 'Recorded By'];
    for (int col = 0; col < lHeaders.length; col++) {
      leavesSheet.cell(CellIndex.indexByColumnRow(columnIndex: col, rowIndex: 3)).value = TextCellValue(lHeaders[col]);
    }

    int lRow = 4;
    if (allLeavesList.isEmpty) {
      leavesSheet.cell(CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: lRow)).value = TextCellValue('No leaves recorded across all faculty in $monthName.');
    } else {
      for (final l in allLeavesList) {
        leavesSheet.cell(CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: lRow)).value = TextCellValue(l['date'] ?? '');
        leavesSheet.cell(CellIndex.indexByColumnRow(columnIndex: 1, rowIndex: lRow)).value = TextCellValue(l['day'] ?? '');
        leavesSheet.cell(CellIndex.indexByColumnRow(columnIndex: 2, rowIndex: lRow)).value = TextCellValue(l['teacher'] ?? '');
        leavesSheet.cell(CellIndex.indexByColumnRow(columnIndex: 3, rowIndex: lRow)).value = TextCellValue(l['reason'] ?? '');
        leavesSheet.cell(CellIndex.indexByColumnRow(columnIndex: 4, rowIndex: lRow)).value = TextCellValue(l['markedBy'] ?? '');
        lRow++;
      }
    }

    final fileBytes = excel.save();
    if (fileBytes != null) {
      final fileName = 'All_Faculty_Presence_${branchId.toUpperCase()}_${DateFormat('MMM_yyyy').format(DateTime(year, month))}.xlsx';
      await _saveAndNotify(fileName, Uint8List.fromList(fileBytes));
    }
  }
}