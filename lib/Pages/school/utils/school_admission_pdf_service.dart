// lib/pages/school/utils/school_admission_pdf_service.dart

import 'package:gmwf/utils/quiet_log.dart';
import 'dart:typed_data';
import 'package:flutter/services.dart' show rootBundle;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import '../models/school_student.dart';
import '../../../services/image_upload_service.dart';
import '../../../services/local_storage_service.dart';
import '../../../services/pdf/gmwf_pdf_theme.dart';

class SchoolAdmissionPdfService {
  static Future<Uint8List> generateAdmissionFormPdf(SchoolStudent student) =>
      buildAdmissionFormPdf(student, branchName: LocalStorageService.getBranchName(student.branchId));

  /// Builds the admission form (GMWF PDF look). [branchName] is the display name.
  static Future<Uint8List> buildAdmissionFormPdf(SchoolStudent student, {required String branchName}) async {
    final fonts = await GmwfPdfFonts.load();
    final doc = pw.Document(theme: fonts.theme);

    // Load School Logo
    pw.ImageProvider? logoImage;
    try {
      final logoData = await rootBundle.load('assets/logo/twt.webp');
      logoImage = pw.MemoryImage(logoData.buffer.asUint8List());
    } catch (_) {
      try {
        final logoData = await rootBundle.load('assets/logo/gmwf-1.webp');
        logoImage = pw.MemoryImage(logoData.buffer.asUint8List());
      } catch (e, st) { logQuiet(e, st, 'school_admission_pdf_service#1'); }
    }

    // Decode Student Photo if present
    pw.ImageProvider? studentPhoto;
    final photoBytes = ImageUploadService.decodeBase64ToBytes(student.photoUrl);
    if (photoBytes != null && photoBytes.isNotEmpty) {
      studentPhoto = pw.MemoryImage(photoBytes);
    }

    pw.TableRow row(String label1, String value1, String label2, String value2) =>
        _buildTableRow(fonts, label1, value1, label2, value2);

    doc.addPage(
      pw.Page(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.all(28),
        build: (pw.Context context) {
          return pw.Container(
            padding: const pw.EdgeInsets.all(18),
            decoration: pw.BoxDecoration(
              border: pw.Border.all(color: GmwfPdfColors.brand, width: 2),
              borderRadius: const pw.BorderRadius.all(pw.Radius.circular(8)),
            ),
            child: pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.stretch,
              children: [
                // ── Header Banner ────────────────────────────────────────────
                pw.Row(
                  crossAxisAlignment: pw.CrossAxisAlignment.center,
                  mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                  children: [
                    if (logoImage != null)
                      pw.Container(
                        width: 58,
                        height: 58,
                        child: pw.Image(logoImage),
                      )
                    else
                      pw.SizedBox(width: 58),

                    pw.Expanded(
                      child: pw.Column(
                        children: [
                          pw.Text(
                            'TALEEM-WA-TARBIYAT SCHOOL SYSTEM',
                            style: pw.TextStyle(
                              fontSize: 15,
                              fontWeight: pw.FontWeight.bold,
                              color: GmwfPdfColors.brand,
                            ),
                          ),
                          pw.SizedBox(height: 2),
                          fonts.urdu('تعلیم و تربیت سکول سسٹم',
                              size: 16, color: GmwfPdfColors.brand, align: pw.TextAlign.center),
                          pw.SizedBox(height: 2),
                          pw.Text(
                            'GULZAR MADINA WELFARE FOUNDATION · ${branchName.toUpperCase()}',
                            style: const pw.TextStyle(fontSize: 8.5, color: GmwfPdfColors.text2),
                          ),
                          fonts.urdu('گلزار مدینہ ویلفیئر فاؤنڈیشن · $branchName',
                              size: 8.5, color: GmwfPdfColors.text2, align: pw.TextAlign.center),
                        ],
                      ),
                    ),

                    // Student Photo Box
                    pw.Container(
                      width: 60,
                      height: 70,
                      decoration: pw.BoxDecoration(
                        border: pw.Border.all(color: GmwfPdfColors.borderStrong, width: 1),
                        borderRadius: const pw.BorderRadius.all(pw.Radius.circular(4)),
                        color: GmwfPdfColors.sunken,
                      ),
                      child: studentPhoto != null
                          ? pw.ClipRRect(
                              horizontalRadius: 4,
                              verticalRadius: 4,
                              child: pw.Image(studentPhoto, fit: pw.BoxFit.cover),
                            )
                          : pw.Center(
                              child: pw.Text(
                                'Affix\nPhoto',
                                textAlign: pw.TextAlign.center,
                                style: const pw.TextStyle(fontSize: 8, color: GmwfPdfColors.muted),
                              ),
                            ),
                    ),
                  ],
                ),

                pw.SizedBox(height: 8),

                // Form Title Ribbon
                pw.Container(
                  padding: const pw.EdgeInsets.symmetric(vertical: 5, horizontal: 10),
                  decoration: const pw.BoxDecoration(
                    color: GmwfPdfColors.brand,
                    borderRadius: pw.BorderRadius.vertical(top: pw.Radius.circular(4)),
                  ),
                  child: pw.Row(
                    mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                    children: [
                      pw.Text(
                        'STUDENT ADMISSION & ENROLLMENT FORM',
                        style: pw.TextStyle(
                          color: GmwfPdfColors.white,
                          fontSize: 10.5,
                          fontWeight: pw.FontWeight.bold,
                        ),
                      ),
                      fonts.urdu('داخلہ فارم', size: 11, color: GmwfPdfColors.white),
                    ],
                  ),
                ),
                GmwfPdf.goldRule(),

                pw.SizedBox(height: 8),

                // Meta Bar: Date, Roll No, Branch
                pw.Container(
                  padding: const pw.EdgeInsets.symmetric(vertical: 4, horizontal: 8),
                  decoration: pw.BoxDecoration(
                    border: pw.Border.all(color: GmwfPdfColors.brandLine, width: 0.8),
                    color: GmwfPdfColors.brandSoft,
                  ),
                  child: pw.Row(
                    mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                    children: [
                      pw.Text(
                        'Admission Date: ${student.admissionDate.isNotEmpty ? student.admissionDate : "—"}',
                        style: pw.TextStyle(fontSize: 9.5, fontWeight: pw.FontWeight.bold, color: GmwfPdfColors.ink),
                      ),
                      pw.Text(
                        'Adm No: ${student.admissionNo} · Roll: ${student.rollNo}',
                        style: pw.TextStyle(fontSize: 10, fontWeight: pw.FontWeight.bold, color: GmwfPdfColors.brand),
                      ),
                      pw.Text(
                        'Branch: $branchName',
                        style: pw.TextStyle(fontSize: 9.5, fontWeight: pw.FontWeight.bold, color: GmwfPdfColors.ink),
                      ),
                    ],
                  ),
                ),

                pw.SizedBox(height: 10),

                // ── Student & Guardian Information Table ─────────────────────
                pw.Table(
                  border: pw.TableBorder.all(color: GmwfPdfColors.border, width: 0.8),
                  children: [
                    row('Student Name (نام طالب علم):', student.name, 'Date of Birth (تاریخ پیدائش):', student.dob.isNotEmpty ? student.dob : '—'),
                    row('Father / Guardian (والد کا نام):', student.guardianName, 'Gender (جنس):', student.gender),
                    row('B-Form Number (ب فارم نمبر):', student.bformNo.isNotEmpty ? student.bformNo : '—', 'Father CNIC (والد کا شناختی کارڈ):', student.guardianCnic.isNotEmpty ? student.guardianCnic : '—'),
                    row('Class & Section (کلاس اور سیکشن):', '${student.grade} - Sec ${student.section}', 'Academic Group (تعلیمی گروپ):', student.academicGroup),
                    row('Father Profession (پیشہ):', student.fatherProfession.isNotEmpty ? student.fatherProfession : '—', 'Contact Phone (فون نمبر):', student.guardianPhone),
                    row('Biometric PIN (بائیو میٹرک پن):', student.biometricPin.isNotEmpty ? student.biometricPin : '—', 'Previous School (سابقہ ادارہ):', student.previousSchool.isNotEmpty ? student.previousSchool : '—'),
                  ],
                ),

                pw.SizedBox(height: 6),

                // Address Row
                pw.Container(
                  padding: const pw.EdgeInsets.all(6),
                  decoration: pw.BoxDecoration(
                    border: pw.Border.all(color: GmwfPdfColors.border, width: 0.8),
                    color: GmwfPdfColors.white,
                  ),
                  child: pw.Row(
                    crossAxisAlignment: pw.CrossAxisAlignment.start,
                    children: [
                      _bilingual(fonts, 'Residential Address (گھر کا پتہ):', size: 9, color: GmwfPdfColors.text2),
                      pw.SizedBox(width: 8),
                      pw.Expanded(
                        child: _value(fonts, student.address.isNotEmpty ? student.address : '—',
                            bold: false, color: GmwfPdfColors.ink),
                      ),
                    ],
                  ),
                ),

                pw.SizedBox(height: 12),

                // ── Rules & Declaration Section ──────────────────────────────
                pw.Container(
                  padding: const pw.EdgeInsets.all(8),
                  decoration: pw.BoxDecoration(
                    color: GmwfPdfColors.surface,
                    border: pw.Border.all(color: GmwfPdfColors.border, width: 0.5),
                    borderRadius: const pw.BorderRadius.all(pw.Radius.circular(4)),
                  ),
                  child: pw.Column(
                    crossAxisAlignment: pw.CrossAxisAlignment.start,
                    children: [
                      _bilingual(fonts, 'Parent / Guardian Undertaking (اقرار نامہ برائے والدین):',
                          size: 9, color: GmwfPdfColors.brand),
                      pw.SizedBox(height: 3),
                      pw.Text(
                        '1. I hereby confirm that the information provided in this admission form is complete, accurate, and true to the best of my knowledge.',
                        style: const pw.TextStyle(fontSize: 7.5, color: GmwfPdfColors.text2),
                      ),
                      pw.Text(
                        '2. I agree to abide by all the rules, discipline, punctuality, and attendance regulations of Taleem-wa-Tarbiyat School System.',
                        style: const pw.TextStyle(fontSize: 7.5, color: GmwfPdfColors.text2),
                      ),
                      pw.SizedBox(height: 2),
                      pw.SizedBox(
                        width: double.infinity,
                        child: fonts.urdu(
                          'میں اس بات کا اقرار کرتا / کرتی ہوں کہ داخلہ فارم میں دی گئی تمام معلومات درست ہیں اور میں ادارہ کے تمام قواعد و ضوابط کا پابند رہوں گا/گی۔',
                          size: 8.5,
                          color: GmwfPdfColors.text2,
                        ),
                      ),
                    ],
                  ),
                ),

                pw.Spacer(),

                // ── Signatures Row ───────────────────────────────────────────
                pw.Row(
                  mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                  crossAxisAlignment: pw.CrossAxisAlignment.end,
                  children: [
                    _signature(fonts, 140, 'Parent / Guardian Signature', 'دستخط والدین / سرپرست'),
                    _signature(fonts, 120, 'Admin / Admission Incharge', 'دستخط داخلہ انچارج'),
                    _signature(fonts, 140, 'Principal Signature & Stamp', 'دستخط پرنسپل و مہر'),
                  ],
                ),
                pw.SizedBox(height: 6),
              ],
            ),
          );
        },
      ),
    );

    return doc.save();
  }

  static pw.Widget _signature(GmwfPdfFonts fonts, double width, String english, String urdu) => pw.Column(
        children: [
          pw.Container(width: width, height: 1, color: GmwfPdfColors.text2),
          pw.SizedBox(height: 4),
          pw.Text(
            english,
            textAlign: pw.TextAlign.center,
            style: pw.TextStyle(fontSize: 8.5, fontWeight: pw.FontWeight.bold, color: GmwfPdfColors.ink),
          ),
          fonts.urdu(urdu, size: 8.5, color: GmwfPdfColors.text2, align: pw.TextAlign.center),
        ],
      );

  /// "English (اردو):" → English line (bold) with the Urdu drawn right-to-left
  /// underneath, so the Urdu letters join correctly.
  static pw.Widget _bilingual(GmwfPdfFonts fonts, String label, {double size = 8.5, PdfColor color = GmwfPdfColors.text2}) {
    final m = RegExp(r'^(.*?)\s*\((.+)\)\s*(:?)\s*$').firstMatch(label);
    final english = m == null ? label : '${m.group(1)}${m.group(3)}';
    final urdu = m?.group(2);
    return pw.Column(
      crossAxisAlignment: pw.CrossAxisAlignment.start,
      mainAxisSize: pw.MainAxisSize.min,
      children: [
        pw.Text(english, style: pw.TextStyle(fontSize: size, fontWeight: pw.FontWeight.bold, color: color)),
        if (urdu != null) fonts.urdu(urdu, size: size, color: color, align: pw.TextAlign.left),
      ],
    );
  }

  static final _urduLetters = RegExp(r'[\u0600-\u06FF\u0750-\u077F\uFB50-\uFDFF\uFE70-\uFEFF]');

  /// A filled-in value: Urdu text (e.g. a name typed in Urdu) is drawn right-to-left.
  static pw.Widget _value(GmwfPdfFonts fonts, String text, {bool bold = true, PdfColor color = GmwfPdfColors.brand}) {
    if (_urduLetters.hasMatch(text)) {
      return fonts.urdu(text, size: 10, color: color, align: pw.TextAlign.left);
    }
    return pw.Text(text, style: pw.TextStyle(fontSize: 9, fontWeight: bold ? pw.FontWeight.bold : pw.FontWeight.normal, color: color));
  }

  static pw.TableRow _buildTableRow(GmwfPdfFonts fonts, String label1, String value1, String label2, String value2) {
    return pw.TableRow(
      children: [
        pw.Container(
          padding: const pw.EdgeInsets.symmetric(horizontal: 6, vertical: 4),
          color: GmwfPdfColors.sunken,
          child: _bilingual(fonts, label1),
        ),
        pw.Container(
          padding: const pw.EdgeInsets.symmetric(horizontal: 6, vertical: 5),
          child: _value(fonts, value1),
        ),
        pw.Container(
          padding: const pw.EdgeInsets.symmetric(horizontal: 6, vertical: 4),
          color: GmwfPdfColors.sunken,
          child: _bilingual(fonts, label2),
        ),
        pw.Container(
          padding: const pw.EdgeInsets.symmetric(horizontal: 6, vertical: 5),
          child: _value(fonts, value2),
        ),
      ],
    );
  }

  static Future<void> printAdmissionSlip(SchoolStudent student) async {
    final pdfBytes = await generateAdmissionFormPdf(student);
    await Printing.layoutPdf(
      name: 'Admission-Form-${student.rollNo}-${student.name.replaceAll(' ', '_')}',
      onLayout: (format) async => pdfBytes,
    );
  }
}
