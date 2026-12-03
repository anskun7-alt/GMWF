// lib/services/pdf/gmwf_pdf_theme.dart
//
// One look for every PDF the app makes (user, 2026-12-03: "follow the GMWF default
// theme for these PDFs … work properly and stay consistent").
//
//   • Colours: the GMWF light theme from gmwf_ui/tokens/tokens.json (emerald brand,
//     gold accent, warm stone neutrals, ink text). Keep these in step with the tokens.
//   • Fonts: Inter (bundled in assets/fonts, so PDFs work offline on every desk) with
//     Amiri as the fallback for Urdu / Arabic letters. Urdu lines must still be drawn
//     right-to-left (pw.TextDirection.rtl) so the letters join in the right order.
//
// PDFs built inside compute() cannot read assets: load [GmwfPdfFonts.loadBytes] on the
// main isolate, pass the map along, and call [GmwfPdfFonts.fromBytes] inside.
//
// Madrassa PDFs are not switched to this file (madrassa code is off-limits).

import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter/foundation.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

/// GMWF theme colours for PDFs (tokens.json → themes.gmwf.light).
class GmwfPdfColors {
  GmwfPdfColors._();

  // Brand (emerald)
  static const brand = PdfColor.fromInt(0xFF13523A); // emerald.800
  static const brandStrong = PdfColor.fromInt(0xFF0C3B29); // emerald.900
  static const brandMid = PdfColor.fromInt(0xFF14724B); // emerald.600
  static const brandSoft = PdfColor.fromInt(0xFFEAF4EE); // emerald.50
  static const brandLine = PdfColor.fromInt(0xFFD2E8DC); // emerald.100
  static const brandOnDark = PdfColor.fromInt(0xFFA3D9BE); // emerald.200 (text on brand)

  // Accent (gold)
  static const accent = PdfColor.fromInt(0xFFCB9B14); // gold.500
  static const accentStrong = PdfColor.fromInt(0xFF85620E); // gold.700
  static const accentSoft = PdfColor.fromInt(0xFFFBF6E8); // gold.50
  static const accentLine = PdfColor.fromInt(0xFFEEDA9C); // gold.200

  // Neutrals (warm stone) and text
  static const ink = PdfColor.fromInt(0xFF121E18); // ink (text primary)
  static const text2 = PdfColor.fromInt(0xFF4A5952); // stone.600 (text secondary)
  static const muted = PdfColor.fromInt(0xFF66756E); // stone.500 (text muted)
  static const border = PdfColor.fromInt(0xFFDED6C5); // stone.150
  static const borderStrong = PdfColor.fromInt(0xFFCCC2AE); // stone.200
  static const surface = PdfColor.fromInt(0xFFFBF8F1); // stone.0
  static const sunken = PdfColor.fromInt(0xFFF4EFE4); // stone.50
  static const white = PdfColors.white;

  // Status
  static const danger = PdfColor.fromInt(0xFFB42318); // red.600
  static const dangerSoft = PdfColor.fromInt(0xFFFDF0EE); // red.50
  static const warning = PdfColor.fromInt(0xFFB45309); // amber.600
  static const warningSoft = PdfColor.fromInt(0xFFFEF6E7); // amber.50
  static const info = PdfColor.fromInt(0xFF1D5FB8); // blue.600
  static const infoSoft = PdfColor.fromInt(0xFFEEF4FD); // blue.50
  static const success = brandMid;
  static const successSoft = brandSoft;
}

/// Inter (+ Amiri for Urdu / Arabic) for PDFs.
class GmwfPdfFonts {
  GmwfPdfFonts._(this.regular, this.semibold, this.bold, this.arabic);

  final pw.Font regular;
  final pw.Font semibold;
  final pw.Font bold;
  final pw.Font arabic;

  static const _files = {
    'regular': 'assets/fonts/Inter-Regular.ttf',
    'semibold': 'assets/fonts/Inter-SemiBold.ttf',
    'bold': 'assets/fonts/Inter-Bold.ttf',
    'arabic': 'assets/fonts/Amiri-Regular.ttf',
  };

  static Map<String, Uint8List>? _bytes;
  static GmwfPdfFonts? _cached;

  /// Raw font files (main isolate only). Cached after the first call.
  static Future<Map<String, Uint8List>> loadBytes() async {
    if (_bytes != null) return _bytes!;
    final out = <String, Uint8List>{};
    for (final e in _files.entries) {
      try {
        out[e.key] = (await rootBundle.load(e.value)).buffer.asUint8List();
      } catch (err) {
        debugPrint('[GmwfPdfFonts] ${e.value} not loaded: $err');
      }
    }
    return _bytes = out;
  }

  /// Fonts from [loadBytes]' map (works inside compute()). Missing files fall back to
  /// Helvetica so a PDF is never lost over a font.
  static GmwfPdfFonts fromBytes(Map<dynamic, dynamic>? bytes) {
    pw.Font f(String key, pw.Font fallback) {
      final b = bytes?[key];
      if (b is Uint8List && b.isNotEmpty) return pw.Font.ttf(ByteData.sublistView(b));
      return fallback;
    }

    final bold = f('bold', pw.Font.helveticaBold());
    return GmwfPdfFonts._(
      f('regular', pw.Font.helvetica()),
      f('semibold', bold),
      bold,
      f('arabic', pw.Font.helvetica()),
    );
  }

  /// Ready-made fonts on the main isolate.
  static Future<GmwfPdfFonts> load() async => _cached ??= fromBytes(await loadBytes());

  /// Document theme: Inter for all text, Amiri for any Urdu / Arabic letter.
  pw.ThemeData get theme => pw.ThemeData.withFont(
        base: regular,
        bold: bold,
        italic: regular,
        boldItalic: bold,
        fontFallback: [arabic],
      );

  pw.TextStyle style(double size, {bool b = false, bool semi = false, PdfColor color = GmwfPdfColors.ink}) =>
      pw.TextStyle(font: b ? bold : (semi ? semibold : regular), fontSize: size, color: color, fontFallback: [arabic]);

  /// An Urdu / Arabic line, right-to-left (letters join correctly).
  pw.Widget urdu(String text, {double size = 10, PdfColor color = GmwfPdfColors.ink, pw.TextAlign align = pw.TextAlign.right}) =>
      pw.Text(text.trim(),
          textDirection: pw.TextDirection.rtl,
          textAlign: align,
          style: pw.TextStyle(font: arabic, fontSize: size, color: color));
}

/// Common GMWF PDF pieces.
class GmwfPdf {
  GmwfPdf._();

  /// Thin gold rule (under page headers).
  static pw.Widget goldRule({double height = 2, double indent = 0}) => pw.Container(
        height: height,
        margin: pw.EdgeInsets.symmetric(horizontal: indent),
        color: GmwfPdfColors.accent,
      );
}
