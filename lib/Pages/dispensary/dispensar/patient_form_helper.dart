import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:intl/intl.dart';

import 'package:gmwf/pages/donations/donations_shared.dart' show branchPhonesFor;
import 'package:gmwf/services/pdf/gmwf_pdf_theme.dart';
import 'package:gmwf/services/vitals/injection_admin.dart';

class PatientFormHelper {
  static bool _isSyrup(String t, String n) =>
      t.contains('syrup') || t.contains('syp') || n.contains('syrup') || n.contains('syp');

  /// True when an explicit medicine type/form is oral or topical (never an injection).
  static bool isOralOrTopicalForm(String type) {
    final t = type.toLowerCase().trim();
    if (t.isEmpty) return false;
    return t.contains('tablet') ||
        t.contains('tab') ||
        t.contains('capsule') ||
        t.contains('cap') ||
        t.contains('syrup') ||
        t.contains('syp') ||
        t.contains('suspension') ||
        t.contains('susp') ||
        t.contains('drop') ||
        t.contains('cream') ||
        t.contains('ointment') ||
        t.contains('oint') ||
        t.contains('gel') ||
        t.contains('lotion') ||
        t.contains('inhaler') ||
        t.contains('sachet') ||
        t.contains('powder');
  }

  /// "IV" / "I.V." or "IM" / "I.M." as standalone route words, not inside Multivitamin, Ivermectin, Rivotril, Ativan, Timolol…
  static final RegExp ivWord = RegExp(r'(^|[^a-z])i\.?v\.?([^a-z]|$)');
  static final RegExp imWord = RegExp(r'(^|[^a-z])i\.?m\.?([^a-z]|$)');
  static final RegExp injWord = RegExp(
    r'(^|[^a-z])(inj\.?|injection|injectable|infusion|inf\.?|drip|ampoule|amp\.|vial)([^a-z]|$)',
  );

  /// Standard IV infusions / fluids that are often prescribed with a blank type.
  static final RegExp infusionNamePattern = RegExp(
    r'(normal\s+saline|\bn/?s\s*(0\.9%|500\s*ml|1000\s*ml|1\s*l)\b|ringer(\x27?s)?(\s+lactate)?|\br/?l\s*(500\s*ml|1000\s*ml|1\s*l)\b|dextrose\s*(saline|water|5%|10%|25%)?|\bd/?s\s*(500\s*ml|1000\s*ml)\b|\bd/?w\s*(5%|10%|500\s*ml)\b|haemaccel|mannitol|hartmann)',
  );

  /// True when a medicine name carries an explicit oral or topical prefix/keyword.
  static final RegExp oralOrTopicalNamePattern = RegExp(
    r'(^|[^a-z])(tab\.?|tablet|cap\.?|capsule|syp\.?|syrup|susp\.?|suspension|drop|drops|cream|oint\.?|ointment|gel|lotion|inhaler|sachet|oral)([^a-z]|$)',
  );

  /// A prescribed item that needs a syringe/needle (injection, drip, infusion, IV, IM,
  /// "Powder for Injection", "Injectable Suspension", "Normal Saline", etc.).
  /// Explicit injection markers are ALWAYS checked BEFORE oral/topical form keywords so
  /// compound types like "Powder for Injection" or "Injectable Suspension" are never missed.
  static bool isInjectablePrescription(String type, String name) {
    final t = type.toLowerCase().trim();
    final n = name.toLowerCase().trim();

    // 1. Check explicit injection / infusion / parenteral route markers in type FIRST
    if (t.contains('injection') ||
        t.contains('injectable') ||
        t.contains('inj') ||
        t.contains('infusion') ||
        t == 'inf' ||
        t == 'inf.' ||
        t.contains('drip') ||
        t.contains('ampoule') ||
        t.contains('vial') ||
        ivWord.hasMatch(t) ||
        imWord.hasMatch(t)) {
      return true;
    }

    // 2. Check explicit injection / IV / IM markers in medicine name
    if (injWord.hasMatch(n) || ivWord.hasMatch(n) || imWord.hasMatch(n)) {
      return true;
    }

    // 3. Check oral or topical forms (only after explicit injection markers have been ruled out)
    if (isOralOrTopicalForm(t) || _isSyrup(t, n)) return false;

    // 4. Catch known IV fluids / infusions (e.g. "Normal Saline", "Ringer Lactate", "Dextrose") when type is blank
    if (infusionNamePattern.hasMatch(n)) return true;

    return false;
  }

  // ── Oral (timed) vs one-time quantity items — user rule, 2026-11-21 ─────────────
  // Only oral medicines have a timing (1+0+1) and a meal time, and they are given for every
  // day of the course. Everything else is a one-time quantity, like an injection: drips /
  // infusions, consumables ("Others" such as alcohol swabs), first aid (plasters such as
  // Sunny Plast), dressings, cannulas, syringes, creams and other topicals.

  static final RegExp _oralTypeWords = RegExp(
    r'(tablet|\btab\b|tab\.|capsule|\bcap\b|cap\.|syrup|\bsyp\b|syp\.|suspension|susp|sachet|powder|oral|lozenge|chewable|elixir)',
  );
  static final RegExp _qtyTypeWords = RegExp(
    r'(consumable|other|dressing|first\s*aid|firstaid|cannula|needle|syringe|drip\s*set|set\b|nebuli|cream|oint|gel|lotion|inhaler|spray|swab|plast|bandage|gauze|cotton|glove|tape|catheter|mask|strip|kit|device|surgical|disposable|eye|ear|nasal|topical|external)',
  );
  static final RegExp _qtyNameWords = RegExp(
    r'(swab|plast|bandage|gauze|cotton|glove|tape|catheter|cannula|needle|syringe|drip\s*set|i\.?v\.?\s*set|dressing|crepe|mask|strip|lancet|spirit|pyodine|savlon|dettol|first\s*aid)',
  );

  /// True when an item is given as a one-time quantity (no timing, no meal, not × days).
  static bool isQuantityOnlyItem(String? type, String? name) {
    final t = (type ?? '').toLowerCase().trim();
    final n = (name ?? '').toLowerCase().trim();
    if (t.contains('syringe') || t.contains('nebuli')) return true;
    if (isInjectablePrescription(t, n)) return true;
    // An explicit oral form wins over everything below ("Powder for Injection" is caught above).
    if (t.isNotEmpty && _oralTypeWords.hasMatch(t)) return false;
    if (t.contains('drop')) {
      // Eye / ear / nose drops are a bottle; oral (paediatric) drops follow a timing.
      return RegExp(r'(eye|ear|nasal|nose|e/d|ophth|otic)').hasMatch('$t $n');
    }
    if (t.isNotEmpty && _qtyTypeWords.hasMatch(t)) return true;
    // No usable type: decide by the name.
    if (_qtyNameWords.hasMatch(n)) return true;
    return false;
  }

  /// [isQuantityOnlyItem] for a prescription line / stock record.
  static bool isQuantityOnly(Map m) => isQuantityOnlyItem(
        (m['type'] ?? m['dosageForm'] ?? m['form'] ?? m['category'] ?? '').toString(),
        (m['name'] ?? m['formula'] ?? '').toString(),
      );

  /// Oral medicine with a timing and meal time, given for every day of the course.
  static bool isOralTimed(Map m) => !isQuantityOnly(m);

  /// True when a prescribed medicine has neither an explicit injectable marker nor a
  /// recognizable oral/topical form, so the UI can show a visible "Unclassified" badge
  /// instead of silently guessing.
  static bool isUnclassifiedMedicine(Map m) {
    final type = (m['type'] ?? m['dosageForm'] ?? '').toString().toLowerCase().trim();
    final name = (m['name'] ?? '').toString().toLowerCase().trim();
    if (isInjectable(m) || isQuantityOnly(m)) return false;
    if (isOralOrTopicalForm(type) || _isSyrup(type, name)) return false;
    if (oralOrTopicalNamePattern.hasMatch(name)) return false;
    return true;
  }

  /// A stock item that is a syringe. 'syr.' is this app's own TYPE abbreviation for syringe
  /// (see _getMedAbbrev in patient_form), but in a NAME "Syr." usually means syrup
  /// ("Syr. Brufen 120ml"), so a name alone never makes a syrup a syringe.
  static bool isSyringeStockItem(String type, String name, String category) {
    final t = type.toLowerCase().trim();
    final n = name.toLowerCase();
    final c = category.toLowerCase();
    if (_isSyrup(t, n) || t.contains('susp') || n.contains('suspension')) return false;
    if (t.contains('syringe') || t == 'syr' || t == 'syr.') return true;
    if (n.contains('syringe') || n.contains('disp. syr') || n.contains('disposable syr')) return true;
    return (c.contains('consumable') || c.contains('disposable')) && (n.contains('syr') || t.contains('syr'));
  }

  static final Map<String, Uint8List> _assetCache = {};
  static pw.Font? _cachedUrduFont;
  static pw.Font? _cachedEnglishFont;
  /// Inter Bold, set by getEnglishFont (explicit ont: styles otherwise lose the bold face).
  static pw.Font? _pdfBoldFont;

  /// Urdu / Arabic for the PDF: passed through as is. The pdf package joins the letters
  /// itself (Urdu letters \u06D2 \u06BA \u0679 \u06BE \u0688 \u0691 included) when the text is drawn right-to-left \u2014
  /// always use [urduPdfText]. Pre-joining with ArabicReshaper and drawing left-to-right
  /// printed the words backwards with loose letters (user, 2026-12-03).
  static String _processUrduText(String text) => text.trim();

  /// One Urdu / Arabic line for a PDF, right-to-left.
  static pw.Widget urduPdfText(String text, pw.TextStyle style, {pw.TextAlign align = pw.TextAlign.right}) =>
      pw.Text(text.trim(), style: style, textDirection: pw.TextDirection.rtl, textAlign: align);

  // ====================== TEXT STYLES (Flutter UI) ======================
  // No fixed colour: with [color] left null the text takes the theme's
  // text colour (light and dark). The unused primaryGreen / primaryRed /
  // textBlack constants were removed in the 2026-12-03 theme pass.
  static TextStyle robotoRegular({double size = 16, Color? color}) =>
      TextStyle(fontFamily: 'Roboto', fontSize: size, color: color);
  static TextStyle robotoBold({double size = 16, Color? color}) =>
      TextStyle(
          fontFamily: 'Roboto',
          fontSize: size,
          color: color,
          fontWeight: FontWeight.bold);
  static TextStyle nooriRegular({double size = 16, Color? color}) =>
      TextStyle(fontFamily: 'Noori', fontSize: size, color: color);

  // ====================== TIMING & MEDICINE HELPERS ======================
  static List<int> parseTiming(String timing) {
    if (timing.isEmpty) return [0, 0, 0];
    final t = timing.trim().toLowerCase();
    if (t == 'od' || t == 'qd') return [1, 0, 0];
    if (t == 'bd' || t == 'bid') return [1, 0, 1];
    if (t == 'tds' || t == 'tid') return [1, 1, 1];
    if (t == 'qid') return [1, 1, 1, 1];
    if (t == 'hs' || t == 'bedtime') return [0, 0, 1];
    if (t == 'sos' || t == 'prn') return [0, 0, 0];
    final clean = timing.replaceAll('/', '+').replaceAll('-', '+').replaceAll(' ', '');
    final parts =
        clean.split('+').map((s) => int.tryParse(s.trim()) ?? 0).toList();
    while (parts.length < 3) {
      parts.add(0);
    }
    return parts.length > 3 && parts[3] > 0 ? parts.sublist(0, 4) : parts.sublist(0, 3);
  }

  /// Urdu names of the timing slots, matching the doctor's "Morning+Evening+Night" box:
  /// 3 slots -> صبح / شام / رات. Four doses a day (1+1+1+1) -> صبح / دوپہر / شام / رات.
  static List<String> urduSlotLabels(int slotCount) =>
      slotCount > 3 ? const ['صبح', 'دوپہر', 'شام', 'رات'] : const ['صبح', 'شام', 'رات'];

  static int totalPerDay(String timing) =>
      parseTiming(timing).reduce((a, b) => a + b);

  /// Normalizes a raw timing input (e.g. "1", "1+0", "1+1", "1+0+1", "0+0+1") into a
  /// canonical 3-slot "m+e+n" string and exact daily unit count.
  /// Unspecified slots ALWAYS default to 0 (never 1).
  static ({String timing, int dailyQty}) resolveCanonicalTiming(
    String rawTiming, {
    String mealTiming = 'After Meal',
  }) {
    final trimmed = rawTiming.trim();
    final isBedtime = mealTiming.toLowerCase().contains('sleep') ||
        mealTiming.toLowerCase().contains('bed');
    // Nothing typed: once a day (never silently twice a day).
    if (trimmed.isEmpty) {
      return isBedtime
          ? (timing: '0+0+1', dailyQty: 1)
          : (timing: '1+0+0', dailyQty: 1);
    }

    // A bare number is "times per day", not "units in the morning":
    // 1 -> 1+0+0 (0+0+1 before sleep), 2 -> 1+0+1, 3 -> 1+1+1, 4 -> 1+1+1+1.
    // Explicit slots ("2+0+0" = two in the morning) are kept as typed below.
    final bare = RegExp(r'^\d+$').hasMatch(trimmed) ? int.tryParse(trimmed) : null;
    if (bare != null && bare > 0) {
      if (bare == 1) {
        return isBedtime ? (timing: '0+0+1', dailyQty: 1) : (timing: '1+0+0', dailyQty: 1);
      }
      if (bare == 2) return (timing: '1+0+1', dailyQty: 2);
      if (bare == 3) return (timing: '1+1+1', dailyQty: 3);
      return (timing: '1+1+1+1', dailyQty: 4);
    }

    final parts = parseTiming(trimmed);
    int m = parts.isNotEmpty ? parts[0] : 0;
    int e = parts.length > 1 ? parts[1] : 0;
    int n = parts.length > 2 ? parts[2] : 0;
    final extra = parts.length > 3 ? parts[3] : 0;
    int sum = m + e + n + extra;

    // If doctor typed a single digit like "1" with "Before Sleep", place it in the night slot
    if (!trimmed.contains('+') &&
        !trimmed.contains('-') &&
        !trimmed.contains('/') &&
        trimmed.length == 1 &&
        isBedtime &&
        m > 0 &&
        e == 0 &&
        n == 0) {
      n = m;
      m = 0;
    }

    if (sum <= 0) {
      if (isBedtime) {
        m = 0;
        e = 0;
        n = 1;
        sum = 1;
      } else {
        m = 1;
        e = 0;
        n = 0;
        sum = 1;
      }
    }

    final canonical = extra > 0 ? '$m+$e+$n+$extra' : '$m+$e+$n';
    return (timing: canonical, dailyQty: sum);
  }

  static bool isInjectable(Map m) {
    final type = (m['type'] ?? m['dosageForm'] ?? '').toString().toLowerCase().trim();
    final name = (m['name'] ?? '').toString().toLowerCase().trim();
    if (type.contains('syringe')) return true;
    return isInjectablePrescription(type, name);
  }

  /// Injection, drip or nebulization: given at the desk for ONE day, whatever the days of the
  /// visit (user, 2026-12-16); only tablets, capsules and syrups follow the days.
  static bool isOneDayOnly(Map m) =>
      (m['type'] ?? '').toString().toLowerCase().contains('nebulization') || isInjectable(m);

  /// The same words for the doctor and the dispenser.
  static String oneDayNote(int days) => days > 1
      ? 'Tablets, capsules and syrups: $days days. Injections, drips and nebulization: 1 day only.'
      : 'Injections, drips and nebulization are always for 1 day only.';

  static bool isInventoryMed(Map m) {
    final invId = m['inventoryId'] ?? m['medicineId'];
    if (invId == null) return false;
    final s = invId.toString().trim().toLowerCase();
    return s.isNotEmpty && s != 'null' && s != 'undefined' && s != '0';
  }

  static String getUnitUrdu(Map med) {
    final type = (med['type'] ?? '').toString().toLowerCase().trim();
    final name = (med['name'] ?? '').toString().toLowerCase();
    final dosage = (med['dosage'] ?? '').toString().toLowerCase();
    if (type.contains('syrup') ||
        type.contains('syp') ||
        name.contains('syrup') ||
        name.contains('syp') ||
        dosage.contains('spoon')) {
      return 'چمچ';
    }
    if (type.contains('capsule') || type.contains('cap')) return 'کیپسول';
    if (type.contains('tablet') || type.contains('tab')) return 'گولی';
    if (isInjectable(med)) {
      if (type.contains('infusion') || type == 'inf' || type == 'inf.' || type.contains('drip') || name.contains('infusion') || name.contains('drip')) {
        return 'ڈرپ';
      }
      return 'ٹیقہ';
    }
    if (isQuantityOnly(med)) return 'عدد';
    return 'گولی';
  }

  static String buildUrduDosageLine(Map med) {
    final timing = med['timing']?.toString() ?? '';
    final quantity = med['quantity'] ?? 1;
    if (isQuantityOnly(med)) return 'مقدار $quantity';

    final unitUrdu = getUnitUrdu(med);
    final parts = parseTiming(timing);

    // Only syrups / spoon-based medicines use fractional spoon amounts
    String spoonPrefix = '';
    final dosage = (med['dosage'] ?? med['dose'] ?? '').toString().toLowerCase();
    if (unitUrdu == 'چمچ') {
      if (dosage.contains('1/2') || dosage.contains('half') || dosage.contains('0.5')) {
        spoonPrefix = 'آدھا ';
      } else if (dosage.contains('1/3')) {
        spoonPrefix = 'ایک تہائی ';
      } else if (dosage.contains('1/4')) {
        spoonPrefix = 'چوتھائی ';
      }
    }

    final labels = urduSlotLabels(parts.length);
    final periods = <String>[
      for (var i = 0; i < parts.length; i++)
        if (parts[i] > 0) '${parts[i]} $spoonPrefix$unitUrdu ${labels[i]}',
    ];
    if (periods.isNotEmpty) return periods.join(' - ');

    final q = quantity is num ? quantity.toInt() : (int.tryParse(quantity.toString()) ?? 1);
    return 'مقدار: $q $unitUrdu';
  }

  static String getMealUrdu(String meal) {
    switch (meal) {
      case 'Empty Stomach':
        return 'خالی پیٹ';
      case 'Before Meal':
        return 'کھانے سے پہلے';
      case 'During Meal':
        return 'کھانے کے دوران';
      case 'After Meal':
        return 'کھانے کے بعد';
      case 'Before Sleep':
        return 'سونے سے پہلے';
      default:
        return '';
    }
  }

  static String _getMedAbbrevStatic(String? type) {
    final t = (type ?? '').toLowerCase();
    if (t.contains('syrup')) return 'syp.';
    if (t.contains('injection')) return 'inj.';
    if (t.contains('tablet')) return 'tab.';
    if (t.contains('capsule')) return 'cap.';
    if (t.contains('drip')) return 'drip.';
    if (t.contains('syringe')) return 'syr.';
    return '';
  }

  /// Returns only the timing string, e.g. "1+1+1" or "Qty: 2" for injectables.
  static String buildEnglishDosageLine(Map med) {
    final timing = med['timing']?.toString() ?? '';
    final quantity = med['quantity'] ?? 1;

    if (isQuantityOnly(med)) {
      return 'Qty: $quantity';
    }

    return timing.isNotEmpty ? timing : 'Qty: $quantity';
  }

  /// English meal label (After Meal / Before Meal / Empty Stomach / Bedtime / With Meal).
  static String getMealEnglish(String rawMeal) {
    final meal = rawMeal.trim();
    final lower = meal.toLowerCase();
    if (lower.contains('after') || lower.contains('بعد')) return 'After Meal';
    if (lower.contains('before sleep') || lower.contains('سونے') || lower.contains('سوتے') || lower.contains('bedtime')) {
      return 'Bedtime';
    }
    if (lower.contains('before') || lower.contains('پہلے')) return 'Before Meal';
    if (lower.contains('empty') || lower.contains('خالی') || lower.contains('نہار')) return 'Empty Stomach';
    if (lower.contains('during') || lower.contains('دوران') || lower.contains('with meal')) return 'With Meal';
    return meal;
  }

  /// Compact numeric timing used when the user prefers the "1+1+1" format
  /// (e.g. "1+0+1", "Single Dose", "2/day").
  static String buildCompactEnglishTiming(Map med) {
    if (isQuantityOnly(med)) return 'Qty ${med['quantity'] ?? med['qty'] ?? 1}';
    final timing = med['timing']?.toString() ?? '';
    final parts = parseTiming(timing);
    final hasParts = parts.any((p) => p > 0);
    if (hasParts) return parts.join('+');
    if (timing.isNotEmpty) return timing;
    final q = med['quantity'] ?? med['qty'] ?? 1;
    final perDay = q is num ? q.toInt() : (int.tryParse(q.toString()) ?? 1);
    return '$perDay/day';
  }

  // ====================== ASSET LOADER ======================
  static Future<Uint8List> loadAssetBytes(String path) async {
    if (_assetCache.containsKey(path)) return _assetCache[path]!;
    try {
      final data = await rootBundle.load(path);
      final bytes = data.buffer.asUint8List();
      _assetCache[path] = bytes;
      return bytes;
    } catch (e) {
      debugPrint('Asset not found: $path');
      return Uint8List(0);
    }
  }

  // ====================== FONT HELPERS ======================
  static Future<pw.Font> getNooriFont() async {
    if (_cachedUrduFont != null) return _cachedUrduFont!;
    try {
      final data = await rootBundle.load('assets/fonts/Amiri-Regular.ttf');
      _cachedUrduFont = pw.Font.ttf(data);
      return _cachedUrduFont!;
    } catch (_) {
      try {
        final data = await rootBundle.load('assets/fonts/NooriNastaliq.ttf');
        _cachedUrduFont = pw.Font.ttf(data);
        return _cachedUrduFont!;
      } catch (_) {
        _cachedUrduFont = pw.Font.helvetica();
        return _cachedUrduFont!;
      }
    }
  }

  static Future<pw.Font> getEnglishFont() async {
    // Inter, the GMWF font (bundled; bold comes from the document theme, see pdfTheme).
    final gf = await GmwfPdfFonts.load();
    _pdfBoldFont = gf.bold;
    _cachedEnglishFont ??= gf.regular;
    return _cachedEnglishFont!;
  }

  // =========================================================================
  // PRINT SLIP — clean, English-only, small page (A5 or thermal 80mm)
  // Contents:
  //   • gmwf-1.png logo  +  "Free Dispensary" title (English only)
  //   • Lab tests (if any)
  //   • Custom medicines (name + dosage + quantity)
  //   • Custom injectables (name + quantity)
  //
  // NO patient name/token, NO Urdu, NO Unicode bullets, NO inventory medicines.
  // =========================================================================
  static Future<Uint8List> generatePrintSlip({
    required Map<String, dynamic> data,
    required String branchName,
  }) async {
    final english = await getEnglishFont();
    final logoBytes = await loadAssetBytes('assets/logo/gmwf-1.webp');

    final isPhysio = data['isPhysiotherapist'] == true;
    final labTests = (data['labResults'] ?? []) as List;
    final prescriptions = (data['prescriptions'] ?? []) as List;

    // Only custom items on the slip
    final customMeds = prescriptions
        .where((m) => !isInventoryMed(m) && !isInjectable(m))
        .toList();
    final customInjectables = prescriptions
        .where((m) => !isInventoryMed(m) && isInjectable(m))
        .toList();

    final teal = PdfColor.fromHex('#00695C');
    final black = PdfColors.black;
    final grey = PdfColors.grey700;

    final pdf = pw.Document(theme: (await GmwfPdfFonts.load()).theme);

    pw.Widget label(String text, {double size = 9, PdfColor? color}) =>
        pw.Text(text,
            style: pw.TextStyle(
                font: english, fontBold: _pdfBoldFont,
                fontSize: size,
                color: color ?? black,
                fontWeight: pw.FontWeight.bold));

    pw.Widget value(String text, {double size = 9}) =>
        pw.Text(text,
            style: pw.TextStyle(font: english, fontBold: _pdfBoldFont, fontSize: size, color: black));

    // Build medicine rows — name left, dosage right — no bullets
    pw.Widget medRow(Map med) {
      final abbrev = _getMedAbbrevStatic(med['type']);
      final name = '$abbrev ${med['name'] ?? ''}'.trim();
      final dosage = buildEnglishDosageLine(med);
      return pw.Padding(
        padding: const pw.EdgeInsets.symmetric(vertical: 2),
        child: pw.Row(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            pw.Expanded(
              flex: 5,
              child: pw.Text(name,
                  style: pw.TextStyle(
                      font: english, fontBold: _pdfBoldFont,
                      fontSize: 9,
                      fontWeight: pw.FontWeight.bold)),
            ),
            pw.SizedBox(width: 6),
            pw.Expanded(
              flex: 5,
              child: pw.Text(dosage,
                  style: pw.TextStyle(
                      font: english, fontBold: _pdfBoldFont, fontSize: 8, color: PdfColors.grey800)),
            ),
          ],
        ),
      );
    }

    pdf.addPage(
      pw.Page(
        // 80mm thermal width; generous height boundary to prevent overflow freezes
        pageFormat: const PdfPageFormat(80 * PdfPageFormat.mm, 500 * PdfPageFormat.mm,
            marginAll: 5 * PdfPageFormat.mm),
        build: (pw.Context ctx) {
          return pw.Column(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            mainAxisSize: pw.MainAxisSize.min,
            children: [
              // ── Header ──────────────────────────────────────────────────
              pw.Row(
                crossAxisAlignment: pw.CrossAxisAlignment.center,
                children: [
                  if (logoBytes.isNotEmpty)
                    pw.Image(pw.MemoryImage(logoBytes), width: 36, height: 36)
                  else
                    pw.SizedBox(width: 36, height: 36),
                  pw.SizedBox(width: 6),
                  pw.Expanded(
                    child: pw.Column(
                      crossAxisAlignment: pw.CrossAxisAlignment.start,
                      children: [
                        pw.Text('Gulzar Madina Welfare Foundation',
                            style: pw.TextStyle(
                                font: english, fontBold: _pdfBoldFont,
                                fontSize: 9,
                                fontWeight: pw.FontWeight.bold,
                                color: teal)),
                        pw.Text('Free Dispensary',
                            style: pw.TextStyle(
                                font: english, fontBold: _pdfBoldFont,
                                fontSize: 8,
                                color: teal)),
                        if (branchName.isNotEmpty && branchName != 'Free Dispensary')
                          pw.Text(branchName,
                              style: pw.TextStyle(
                                  font: english, fontBold: _pdfBoldFont, fontSize: 7, color: grey)),
                      ],
                    ),
                  ),
                ],
              ),
              pw.Divider(thickness: 0.5, color: grey),

              // ── Lab Tests ────────────────────────────────────────────────
              if (labTests.isNotEmpty) ...[
                label(isPhysio ? 'Physiotherapies' : 'Lab Tests', size: 9, color: teal),
                pw.SizedBox(height: 3),
                ...labTests.map((lab) => pw.Padding(
                      padding: const pw.EdgeInsets.symmetric(vertical: 1),
                      child: pw.Text(lab['name']?.toString() ?? '',
                          style: pw.TextStyle(font: english, fontBold: _pdfBoldFont, fontSize: 9)),
                    )),
              ],

              // ── Custom Medicines ─────────────────────────────────────────
              if (customMeds.isNotEmpty) ...[
                pw.Divider(thickness: 0.4, color: grey),
                label('Medicines', size: 9, color: teal),
                pw.SizedBox(height: 3),
                ...customMeds.map((m) => medRow(m)),
              ],

              // ── Custom Injectables ───────────────────────────────────────
              if (customInjectables.isNotEmpty) ...[
                pw.Divider(thickness: 0.4, color: grey),
                label('Injectables', size: 9, color: teal),
                pw.SizedBox(height: 3),
                ...customInjectables.map((m) => medRow(m)),
              ],

              // ── Footer ───────────────────────────────────────────────────
              pw.Divider(thickness: 0.5, color: grey),
              pw.Center(
                child: pw.Text('gulzarmadina.com',
                    style: pw.TextStyle(
                        font: english, fontBold: _pdfBoldFont, fontSize: 7, color: grey)),
              ),
            ],
          );
        },
      ),
    );

    return pdf.save();
  }

  // ====================== PDF HEADER (WhatsApp / full doc) =================
  static pw.Widget buildPdfHeader(
    pw.Font english,
    pw.Font urdu,
    Uint8List logoBytes,
    Uint8List moonBytes,
    String doctorName, {
    required bool isPrint,
    bool includeDoctor = true,
  }) {
    final textColor = PdfColors.green;
    final drColor = isPrint ? PdfColors.green : PdfColors.red;
    final logoSize = isPrint ? 70.0 : 85.0;
    final titleSize1 = isPrint ? 18.0 : 28.0;
    final titleSize2 = isPrint ? 16.0 : 26.0;
    final titleSize3 = isPrint ? 14.0 : 24.0;
    final doctorSize = isPrint ? 12.0 : 22.0;
    return pw.Column(children: [
      pw.Row(
        mainAxisAlignment: pw.MainAxisAlignment.start,
        children: [
          if (logoBytes.isNotEmpty)
            pw.Image(pw.MemoryImage(logoBytes),
                width: logoSize, height: logoSize)
          else
            pw.SizedBox(width: logoSize, height: logoSize),
          pw.SizedBox(width: 8),
          pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
            pw.Text('Gulzar Madina Welfare Foundation',
                style: pw.TextStyle(
                    font: english, fontBold: _pdfBoldFont,
                    fontSize: titleSize2,
                    fontWeight: pw.FontWeight.bold,
                    color: textColor)),
            pw.Text('Free Dispensary',
                style: pw.TextStyle(
                    font: english, fontBold: _pdfBoldFont,
                    fontSize: titleSize3,
                    fontWeight: pw.FontWeight.bold,
                    color: textColor)),
          ]),
        ],
      ),
      pw.SizedBox(height: isPrint ? 4 : 16),
      if (includeDoctor)
        pw.Align(
          alignment: pw.Alignment.centerLeft,
          child: pw.Padding(
            padding: const pw.EdgeInsets.only(left: 20),
            child: pw.Text(
              doctorName.isNotEmpty ? 'Dr. $doctorName' : 'Dr. ____________',
              style: pw.TextStyle(
                  color: drColor,
                  fontSize: doctorSize,
                  fontWeight: pw.FontWeight.bold,
                  font: english, fontBold: _pdfBoldFont),
            ),
          ),
        ),
    ]);
  }

  static pw.Widget buildPdfLabColumn(pw.Font english, List labTests,
      {required bool isPrint, bool isPhysio = false}) {
    final titleColor = PdfColors.green;
    final titleSize = isPrint ? 12.0 : 18.0;
    final itemSize = isPrint ? 10.0 : 16.0;
    final paddingVertical = isPrint ? 2.0 : 6.0;
    final titleText = isPhysio ? 'Physiotherapies' : 'Lab Tests';
    return pw.Column(
      crossAxisAlignment: pw.CrossAxisAlignment.start,
      children: [
        pw.Text(titleText,
            style: pw.TextStyle(
                font: english, fontBold: _pdfBoldFont,
                fontSize: titleSize,
                fontWeight: pw.FontWeight.bold,
                color: titleColor)),
        pw.SizedBox(height: isPrint ? 2 : 8),
        ...labTests.map((item) => pw.Padding(
              padding: pw.EdgeInsets.symmetric(vertical: paddingVertical),
              child: pw.Text(item['name'] ?? '',
                  style: pw.TextStyle(
                      fontSize: itemSize,
                      color: PdfColors.black,
                      font: english, fontBold: _pdfBoldFont,
                      fontWeight: pw.FontWeight.bold)),
            )),
      ],
    );
  }

  static pw.Widget buildPdfRightColumn(
    pw.Font english,
    pw.Font urdu,
    Uint8List rxBytes,
    String patientName,
    String diagnosis,
    List inventoryMeds,
    List inventoryInjectables,
    List customMeds,
    List customInjectables, {
    required bool isPrint,
    required String gender,
    required String age,
  }) {
    final textColor = PdfColors.green;
    final patientSize = isPrint ? 10.0 : 16.0;
    final diagTitleSize = isPrint ? 12.0 : 18.0;
    final diagSize = isPrint ? 10.0 : 16.0;
    final patientStyle = pw.TextStyle(font: english, fontBold: _pdfBoldFont, fontSize: patientSize);
    final labelStyle =
        pw.TextStyle(color: textColor, fontWeight: pw.FontWeight.bold);

    return pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
      pw.RichText(
        text: pw.TextSpan(style: patientStyle, children: [
          pw.TextSpan(text: 'Patient: ', style: labelStyle),
          pw.TextSpan(text: patientName),
          const pw.TextSpan(text: ' '),
          pw.TextSpan(text: 'Gender: ', style: labelStyle),
          pw.TextSpan(text: gender),
          const pw.TextSpan(text: ' '),
          pw.TextSpan(text: 'Age: ', style: labelStyle),
          pw.TextSpan(text: age),
        ]),
      ),
      if (diagnosis.isNotEmpty && !isPrint) ...[
        pw.SizedBox(height: 20),
        if (rxBytes.isNotEmpty)
          pw.Image(pw.MemoryImage(rxBytes),
              width: isPrint ? 30 : 40, height: isPrint ? 30 : 40),
        pw.SizedBox(height: 6),
        pw.Text('Diagnosis',
            style: pw.TextStyle(
                font: english, fontBold: _pdfBoldFont,
                fontSize: diagTitleSize,
                fontWeight: pw.FontWeight.bold,
                color: textColor)),
        pw.Text(diagnosis,
            style: pw.TextStyle(fontSize: diagSize, font: english, fontBold: _pdfBoldFont)),
      ],
      ...buildPdfMedicineSections(english, urdu,
          isPrint: isPrint,
          inventoryMeds: inventoryMeds,
          inventoryInjectables: inventoryInjectables,
          customMeds: customMeds,
          customInjectables: customInjectables),
    ]);
  }

  static pw.Widget buildPdfFooter(pw.Font english, String branchName) =>
      pw.Center(
        child: pw.Column(children: [
          pw.Text('Gulzar Madina $branchName',
              style: pw.TextStyle(
                  fontSize: 12,
                  fontWeight: pw.FontWeight.bold,
                  color: PdfColors.black,
                  font: english, fontBold: _pdfBoldFont)),
          pw.Text('Website: gulzarmadina.com',
              style: pw.TextStyle(
                  fontSize: 10, color: PdfColors.grey, font: english, fontBold: _pdfBoldFont)),
        ]),
      );

  static pw.Widget pdfVerticalDivider() => pw.Container(
      width: 1,
      height: 400,
      color: PdfColors.grey400,
      margin: const pw.EdgeInsets.symmetric(horizontal: 20));

  static List<pw.Widget> buildPdfMedicineSections(
    pw.Font english,
    pw.Font urdu, {
    required bool isPrint,
    required List inventoryMeds,
    required List inventoryInjectables,
    required List customMeds,
    required List customInjectables,
  }) {
    final sections = <pw.Widget>[];
    final titleSize = isPrint ? 12.0 : 18.0;
    final spacing = isPrint ? 10.0 : 20.0;

    void add(String title, List items, {bool inj = false}) {
      if (items.isEmpty) return;
      sections.add(pw.SizedBox(height: spacing));
      sections.add(pw.Text(title,
          style: pw.TextStyle(
              font: english, fontBold: _pdfBoldFont,
              fontSize: titleSize,
              fontWeight: pw.FontWeight.bold,
              color: PdfColors.green)));
      sections.addAll(buildPdfMedicineItems(english, urdu, items,
          isPrint: isPrint, isInjectable: inj));
    }

    add('Inventory Medicines', inventoryMeds);
    add('Inventory Injectables', inventoryInjectables, inj: true);
    add('Custom Medicines', customMeds);
    add('Custom Injectables', customInjectables, inj: true);
    return sections;
  }

  static List<pw.Widget> buildPdfMedicineItems(
    pw.Font english,
    pw.Font urdu,
    List items, {
    required bool isPrint,
    required bool isInjectable,
  }) {
    final timingColor = isPrint ? PdfColors.black : PdfColors.green;
    final totalColor = isPrint ? PdfColors.black : PdfColors.red;
    final paddingVertical = isPrint ? 2.0 : 6.0;
    final nameSize = isPrint ? 10.0 : 16.0;
    final timingSize = isPrint ? 10.0 : 16.0;
    final totalSize = isPrint ? 9.0 : 15.0;
    final urduSize = isPrint ? 8.0 : 14.0;

    return items.map((m) {
      final rawName = m['name']?.toString() ?? '';
      final prefixType = _getMedAbbrevStatic(m['type']);
      final doseStr = (m['dose'] ?? m['dosage'] ?? '').toString().trim();
      final doseSuffix = doseStr.isNotEmpty ? ' ($doseStr)' : '';
      final name = '$prefixType$rawName$doseSuffix'.trim();
      final timing = m['timing']?.toString() ?? '';
      final quantity = m['quantity'] ?? 1;
      final total = totalPerDay(timing);
      final timingDisp = timing.replaceAll('+', '+');
      final urduTiming = _processUrduText(buildUrduDosageLine(m));
      final urduDose = (total <= 0 && !isInjectable)
          ? _processUrduText('مقدار: $quantity ${getUnitUrdu(m)}')
          : '';
      final mealUrdu = _processUrduText(getMealUrdu(m['meal']?.toString() ?? ''));
      final showTiming = !isInjectable && total > 0;
      final showQty = isInjectable;

      if (isPrint) {
        final dosage = buildEnglishDosageLine(m);
        return pw.Padding(
          padding: pw.EdgeInsets.symmetric(vertical: paddingVertical),
          child: pw.Row(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
              pw.Expanded(
                flex: 5,
                child: pw.Text(name,
                    style: pw.TextStyle(
                        font: english, fontBold: _pdfBoldFont,
                        fontSize: nameSize,
                        fontWeight: pw.FontWeight.bold)),
              ),
              pw.SizedBox(width: 6),
              pw.Expanded(
                flex: 5,
                child: pw.Text(dosage,
                    style: pw.TextStyle(
                        font: english, fontBold: _pdfBoldFont, fontSize: nameSize - 1, color: PdfColors.grey800)),
              ),
            ],
          ),
        );
      } else {
        final mealText = (m['meal'] ?? '').toString().trim();
        return pw.Padding(
          padding: pw.EdgeInsets.symmetric(vertical: paddingVertical),
          child: pw.Column(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
              pw.Row(children: [
                pw.Expanded(
                  flex: 5,
                  child: pw.Text(name,
                      style: pw.TextStyle(
                          font: english, fontBold: _pdfBoldFont,
                          fontSize: nameSize,
                          fontWeight: pw.FontWeight.bold)),
                ),
                if (showTiming)
                  pw.Expanded(
                    flex: 5,
                    child: pw.RichText(
                      text: pw.TextSpan(children: [
                        pw.TextSpan(
                            text: timingDisp,
                            style: pw.TextStyle(
                                font: english, fontBold: _pdfBoldFont,
                                fontSize: timingSize,
                                fontWeight: pw.FontWeight.bold,
                                color: timingColor)),
                        const pw.TextSpan(text: ' '),
                        pw.TextSpan(
                            text: '($total/day)',
                            style: pw.TextStyle(
                                font: english, fontBold: _pdfBoldFont,
                                fontSize: totalSize,
                                fontWeight: pw.FontWeight.bold,
                                color: totalColor)),
                      ]),
                    ),
                  ),
                if (showQty)
                  pw.Expanded(
                    flex: 5,
                    child: pw.Text('Qty: $quantity',
                        style: pw.TextStyle(
                            font: english, fontBold: _pdfBoldFont,
                            fontSize: timingSize,
                            fontWeight: pw.FontWeight.bold,
                            color: timingColor)),
                  ),
              ]),
              if (mealText.isNotEmpty)
                pw.Padding(
                  padding: const pw.EdgeInsets.only(top: 2),
                  child: pw.Text(
                    mealText,
                    style: pw.TextStyle(
                      font: english, fontBold: _pdfBoldFont,
                      fontSize: nameSize - 2,
                      color: PdfColors.grey700,
                    ),
                  ),
                ),
            ],
          ),
        );
      }
    }).toList();
  }

  // ====================== Modern WhatsApp Prescription PDF =========================
  static Future<Uint8List> generateWhatsAppPdf(
    Map<String, dynamic> data,
    String branchName,
    String gender,
    String age,
  ) async {
    final pdf = pw.Document(theme: (await GmwfPdfFonts.load()).theme);
    final english = await getEnglishFont();
    final urdu = await getNooriFont();
    final logoBytes = await loadAssetBytes('assets/logo/gmwf-1.webp');

    final doctorName = data['doctorName']?.toString() ?? '';
    String patientName = 'Patient';
    final candidateNames = [data['patientName'], data['name'], data['patient_name']];
    for (var c in candidateNames) {
      if (c != null) {
        final str = c.toString().trim();
        if (str.isNotEmpty && str != '0') {
          patientName = str;
          break;
        }
      }
    }
    final diagnosis = data['diagnosis']?.toString() ?? '';
    final serial = data['tokenNumber'] ?? data['serial'] ?? data['token'] ?? data['id'] ?? 'N/A';
    final labTests = (data['labResults'] ?? []) as List;
    final prescriptions = (data['prescriptions'] ?? []) as List;

    final isPhysio = data['isPhysiotherapist'] == true;
    // GMWF theme (gmwf_ui tokens, light): emerald brand, gold accent, warm stone neutrals.
    final tealDark = PdfColor.fromHex('#13523A'); // emerald.800 (brand)
    final gold = PdfColor.fromHex('#CB9B14'); // gold.500 (accent)
    final tealLight = PdfColor.fromHex('#EAF4EE'); // emerald.50
    final textDark = PdfColor.fromHex('#121E18'); // ink
    final textMuted = PdfColor.fromHex('#66756E'); // stone.500
    final borderGrey = PdfColor.fromHex('#DED6C5'); // stone.150
    final bgLight = PdfColor.fromHex('#FBF8F1'); // stone.0

    final dateStr = DateFormat('dd-MM-yyyy, hh:mm a').format(DateTime.now());

    pdf.addPage(
      pw.Page(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.all(24),
        build: (pw.Context ctx) {
          return pw.Column(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
              // ── 1. Modern Header ───────────────────────────────────────
              pw.Container(
                padding: const pw.EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                decoration: pw.BoxDecoration(
                  color: tealDark,
                  borderRadius: const pw.BorderRadius.all(pw.Radius.circular(10)),
                ),
                child: pw.Row(
                  children: [
                    if (logoBytes.isNotEmpty)
                      pw.Container(
                        width: 44,
                        height: 44,
                        decoration: const pw.BoxDecoration(
                          color: PdfColors.white,
                          shape: pw.BoxShape.circle,
                        ),
                        padding: const pw.EdgeInsets.all(3),
                        child: pw.Image(pw.MemoryImage(logoBytes)),
                      ),
                    if (logoBytes.isNotEmpty) pw.SizedBox(width: 12),
                    pw.Expanded(
                      child: pw.Column(
                        crossAxisAlignment: pw.CrossAxisAlignment.start,
                        children: [
                          pw.Text(
                            'GULZAR MADINA WELFARE FOUNDATION',
                            style: pw.TextStyle(
                              font: english, fontBold: _pdfBoldFont,
                              fontSize: 13,
                              fontWeight: pw.FontWeight.bold,
                              color: PdfColors.white,
                              letterSpacing: 0.5,
                            ),
                          ),
                          pw.SizedBox(height: 2),
                          pw.Text(
                            'Free Medical Dispensary & Clinical Welfare Services',
                            style: pw.TextStyle(
                              font: english, fontBold: _pdfBoldFont,
                              fontSize: 9.5,
                              color: PdfColor.fromHex('#A3D9BE'),
                            ),
                          ),
                        ],
                      ),
                    ),
                    pw.Container(
                      padding: const pw.EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                      decoration: pw.BoxDecoration(
                        color: PdfColors.white,
                        borderRadius: const pw.BorderRadius.all(pw.Radius.circular(6)),
                      ),
                      child: pw.Column(
                        crossAxisAlignment: pw.CrossAxisAlignment.end,
                        children: [
                          pw.Text(
                            'PRESCRIPTION',
                            style: pw.TextStyle(
                              font: english, fontBold: _pdfBoldFont,
                              fontSize: 8.5,
                              fontWeight: pw.FontWeight.bold,
                              color: tealDark,
                            ),
                          ),
                          pw.Text(
                            'Slip #$serial',
                            style: pw.TextStyle(
                              font: english, fontBold: _pdfBoldFont,
                              fontSize: 8.5,
                              fontWeight: pw.FontWeight.bold,
                              color: textDark,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),

              pw.Container(
                height: 2,
                margin: const pw.EdgeInsets.symmetric(horizontal: 14),
                color: gold,
              ),
              pw.SizedBox(height: 10),

              // ── 2. Patient & Clinical Metadata Card ───────────────────────
              pw.Container(
                padding: const pw.EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                decoration: pw.BoxDecoration(
                  color: bgLight,
                  borderRadius: const pw.BorderRadius.all(pw.Radius.circular(8)),
                  border: pw.Border.all(color: borderGrey, width: 1),
                ),
                // Label above value, two tidy rows (user, 2026-12-03: no "Status: Verified
                // Patient", no "Dr." — the label already says doctor).
                child: pw.Column(
                  children: [
                    pw.Row(
                      crossAxisAlignment: pw.CrossAxisAlignment.start,
                      children: [
                        pw.Expanded(flex: 4, child: _pdfField(english, 'PATIENT', patientName, big: true)),
                        pw.Expanded(flex: 3, child: _pdfField(english, 'AGE / GENDER', '${_ageLabel(age)} / ${_titleCase(gender)}')),
                        pw.Expanded(flex: 3, child: _pdfField(english, 'TOKEN NO.', '$serial')),
                      ],
                    ),
                    pw.SizedBox(height: 8),
                    pw.Row(
                      crossAxisAlignment: pw.CrossAxisAlignment.start,
                      children: [
                        pw.Expanded(flex: 4, child: _pdfField(english, 'CONSULTANT DOCTOR', _doctorLabel(doctorName))),
                        pw.Expanded(flex: 3, child: _pdfField(english, 'DISPENSARY', _titleCase(branchName))),
                        pw.Expanded(flex: 3, child: _pdfField(english, 'VISIT DATE', dateStr)),
                      ],
                    ),
                  ],
                ),
              ),
              if (diagnosis.isNotEmpty || labTests.isNotEmpty) ...[
                pw.SizedBox(height: 10),
                pw.Row(
                  crossAxisAlignment: pw.CrossAxisAlignment.start,
                  children: [
                    if (diagnosis.isNotEmpty)
                      pw.Expanded(
                        flex: 6,
                        child: pw.Container(
                          padding: const pw.EdgeInsets.all(10),
                          decoration: pw.BoxDecoration(
                            color: PdfColor.fromHex('#EAF4EE'),
                            borderRadius: const pw.BorderRadius.all(pw.Radius.circular(8)),
                            border: pw.Border.all(color: PdfColor.fromHex('#D2E8DC'), width: 0.8),
                          ),
                          child: pw.Row(
                            crossAxisAlignment: pw.CrossAxisAlignment.start,
                            children: [
                              pw.Container(
                                padding: const pw.EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                                decoration: pw.BoxDecoration(
                                  color: tealDark,
                                  borderRadius: const pw.BorderRadius.all(pw.Radius.circular(4)),
                                ),
                                child: pw.Text(
                                  'Rx',
                                  style: pw.TextStyle(
                                    font: english, fontBold: _pdfBoldFont,
                                    fontSize: 10,
                                    fontWeight: pw.FontWeight.bold,
                                    color: PdfColors.white,
                                  ),
                                ),
                              ),
                              pw.SizedBox(width: 8),
                              pw.Expanded(
                                child: pw.Column(
                                  crossAxisAlignment: pw.CrossAxisAlignment.start,
                                  children: [
                                    pw.Text(
                                      'Diagnosis',
                                      style: pw.TextStyle(
                                        font: english, fontBold: _pdfBoldFont,
                                        fontSize: 8.5,
                                        fontWeight: pw.FontWeight.bold,
                                        color: tealDark,
                                      ),
                                    ),
                                    pw.SizedBox(height: 2),
                                    pw.Text(
                                      diagnosis,
                                      style: pw.TextStyle(
                                        font: english, fontBold: _pdfBoldFont,
                                        fontSize: 9.5,
                                        color: textDark,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    if (diagnosis.isNotEmpty && labTests.isNotEmpty) pw.SizedBox(width: 10),
                    if (labTests.isNotEmpty)
                      pw.Expanded(
                        flex: 4,
                        child: pw.Container(
                          padding: const pw.EdgeInsets.all(10),
                          decoration: pw.BoxDecoration(
                            color: PdfColor.fromHex('#FBF6E8'),
                            borderRadius: const pw.BorderRadius.all(pw.Radius.circular(8)),
                            border: pw.Border.all(color: PdfColor.fromHex('#EEDA9C'), width: 0.8),
                          ),
                          child: pw.Column(
                            crossAxisAlignment: pw.CrossAxisAlignment.start,
                            children: [
                              // Advice, not a finding (user, 2026-12-03: "the tests feel like a diagnosis").
                              pw.Text(
                                isPhysio ? 'Suggested Physiotherapy' : 'Suggested Lab Tests',
                                style: pw.TextStyle(
                                  font: english, fontBold: _pdfBoldFont,
                                  fontSize: 8.5,
                                  fontWeight: pw.FontWeight.bold,
                                  color: PdfColor.fromHex('#85620E'),
                                ),
                              ),
                              pw.SizedBox(height: 1),
                              pw.Text(
                                isPhysio
                                    ? 'Advised by the doctor, if possible.'
                                    : 'Advised by the doctor. Please get these done if possible and bring the results on your next visit.',
                                style: pw.TextStyle(font: english, fontBold: _pdfBoldFont, fontSize: 7, color: textMuted),
                              ),
                              pw.SizedBox(height: 4),
                              ...labTests.map((t) => pw.Padding(
                                    padding: const pw.EdgeInsets.only(bottom: 1.5),
                                    child: pw.Row(
                                      crossAxisAlignment: pw.CrossAxisAlignment.center,
                                      children: [
                                        pw.Container(
                                          width: 3.5,
                                          height: 3.5,
                                          decoration: pw.BoxDecoration(
                                            color: PdfColor.fromHex('#85620E'),
                                            shape: pw.BoxShape.circle,
                                          ),
                                        ),
                                        pw.SizedBox(width: 5),
                                        pw.Expanded(
                                          child: pw.Text(
                                            '${t is Map ? (t['name'] ?? '') : t}',
                                            style: pw.TextStyle(font: english, fontBold: _pdfBoldFont, fontSize: 8.5, color: textDark),
                                          ),
                                        ),
                                      ],
                                    ),
                                  )),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
              ],

              pw.SizedBox(height: 10),

              // ── 3. Prescribed Medicines Section ───────────────────────────
              pw.Container(
                decoration: pw.BoxDecoration(
                  border: pw.Border.all(color: borderGrey, width: 1),
                  borderRadius: const pw.BorderRadius.all(pw.Radius.circular(8)),
                ),
                child: pw.Column(
                  children: [
                    // Table Header
                    pw.Container(
                      padding: const pw.EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                      decoration: pw.BoxDecoration(
                        color: PdfColor.fromHex('#F4EFE4'),
                        borderRadius: const pw.BorderRadius.vertical(top: pw.Radius.circular(7)),
                      ),
                      child: pw.Row(
                        children: [
                          pw.SizedBox(
                            width: 24,
                            child: pw.Text('#', style: pw.TextStyle(font: english, fontBold: _pdfBoldFont, fontSize: 8.5, fontWeight: pw.FontWeight.bold, color: textMuted)),
                          ),
                          pw.Expanded(
                            flex: 6,
                            child: pw.Text('MEDICINE', style: pw.TextStyle(font: english, fontBold: _pdfBoldFont, fontSize: 8.5, fontWeight: pw.FontWeight.bold, color: textMuted)),
                          ),
                          pw.Expanded(
                            flex: 3,
                            child: pw.Text('TIMING', style: pw.TextStyle(font: english, fontBold: _pdfBoldFont, fontSize: 8.5, fontWeight: pw.FontWeight.bold, color: textMuted)),
                          ),
                          pw.Expanded(
                            flex: 2,
                            child: pw.Text('QTY', style: pw.TextStyle(font: english, fontBold: _pdfBoldFont, fontSize: 8.5, fontWeight: pw.FontWeight.bold, color: textMuted)),
                          ),
                          pw.Expanded(
                            flex: 5,
                            child: pw.Row(children: [
                              pw.Text('INSTRUCTIONS', style: pw.TextStyle(font: english, fontBold: _pdfBoldFont, fontSize: 8.5, fontWeight: pw.FontWeight.bold, color: textMuted)),
                              pw.Spacer(),
                              urduPdfText('ہدایات', pw.TextStyle(font: urdu, fontSize: 9, color: textMuted)),
                            ]),
                          ),
                        ],
                      ),
                    ),

                    // Table Rows
                    if (prescriptions.isEmpty)
                      pw.Padding(
                        padding: const pw.EdgeInsets.all(16),
                        child: pw.Center(
                          child: pw.Text(
                            'No prescription items recorded.',
                            style: pw.TextStyle(font: english, fontBold: _pdfBoldFont, fontSize: 9.5, color: textMuted),
                          ),
                        ),
                      )
                    else
                      ...List.generate(prescriptions.length, (i) {
                        final m = prescriptions[i];
                        final isEven = i % 2 == 0;
                        final rawName = m['name']?.toString() ?? '';
                        final prefix = _getMedAbbrevStatic(m['type']);
                        final dose = (m['dose'] ?? m['dosage'] ?? '').toString().trim();
                        // Name on its own line; form and dose small underneath.
                        final formWord = prefix.replaceAll('.', '').trim();
                        final nameSub = [
                          if (formWord.isNotEmpty) formWord[0].toUpperCase() + formWord.substring(1) + '.',
                          if (dose.isNotEmpty) dose,
                        ].join('  |  ');
                        final timing = m['timing']?.toString() ?? '';
                        final qty = m['quantity'] ?? 1;
                        final meal = (m['meal'] ?? '').toString().trim();
                        final mealUrdu = getMealUrdu(meal);
                        final urduDosage = buildUrduDosageLine(m);
                        final isInj = isInjectable(m);

                        return pw.Container(
                          padding: const pw.EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                          decoration: pw.BoxDecoration(
                            color: isEven ? PdfColors.white : bgLight,
                            border: i == prescriptions.length - 1
                                ? null
                                : pw.Border(bottom: pw.BorderSide(color: borderGrey, width: 0.5)),
                          ),
                          child: pw.Row(
                            crossAxisAlignment: pw.CrossAxisAlignment.center,
                            children: [
                              pw.SizedBox(
                                width: 24,
                                child: pw.Text('${i + 1}', style: pw.TextStyle(font: english, fontBold: _pdfBoldFont, fontSize: 8.5, fontWeight: pw.FontWeight.bold, color: tealDark)),
                              ),
                              pw.Expanded(
                                flex: 6,
                                child: pw.Padding(
                                  padding: const pw.EdgeInsets.only(right: 8),
                                  child: pw.Column(
                                    crossAxisAlignment: pw.CrossAxisAlignment.start,
                                    children: [
                                      pw.Text(
                                        rawName,
                                        style: pw.TextStyle(font: english, fontBold: _pdfBoldFont, fontSize: 10, fontWeight: pw.FontWeight.bold, color: textDark),
                                      ),
                                      if (nameSub.isNotEmpty)
                                        pw.Padding(
                                          padding: const pw.EdgeInsets.only(top: 1.5),
                                          child: pw.Text(nameSub, style: pw.TextStyle(font: english, fontBold: _pdfBoldFont, fontSize: 8, color: textMuted)),
                                        ),
                                      // How to give (injections / drips), as the doctor set it.
                                      if (m is Map && InjectionAdmin.lineIn(m, prescriptions).isNotEmpty)
                                        pw.Padding(
                                          padding: const pw.EdgeInsets.only(top: 1.5),
                                          child: pw.Text(
                                            InjectionAdmin.lineIn(m, prescriptions),
                                            style: pw.TextStyle(font: english, fontBold: _pdfBoldFont, fontSize: 8, color: textDark),
                                          ),
                                        ),
                                    ],
                                  ),
                                ),
                              ),
                              pw.Expanded(
                                flex: 3,
                                child: pw.Align(
                                  alignment: pw.Alignment.centerLeft,
                                  child: (isInj || timing.isNotEmpty)
                                      ? pw.Container(
                                          padding: const pw.EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
                                          decoration: pw.BoxDecoration(
                                            color: tealLight,
                                            borderRadius: const pw.BorderRadius.all(pw.Radius.circular(4)),
                                          ),
                                          child: pw.Text(
                                            isInj ? 'Single dose' : timing,
                                            style: pw.TextStyle(font: english, fontBold: _pdfBoldFont, fontSize: 8.5, fontWeight: pw.FontWeight.bold, color: tealDark),
                                          ),
                                        )
                                      : pw.Text('-', style: pw.TextStyle(font: english, fontSize: 9, color: textMuted)),
                                ),
                              ),
                              pw.Expanded(
                                flex: 2,
                                child: pw.Text(
                                  '$qty',
                                  style: pw.TextStyle(font: english, fontBold: _pdfBoldFont, fontSize: 9, fontWeight: pw.FontWeight.bold, color: textDark),
                                ),
                              ),
                              pw.Expanded(
                                flex: 5,
                                child: pw.Column(
                                  crossAxisAlignment: pw.CrossAxisAlignment.stretch,
                                  children: [
                                    if (meal.isNotEmpty)
                                      pw.Text(
                                        meal,
                                        style: pw.TextStyle(font: english, fontBold: _pdfBoldFont, fontSize: 8.5, color: textMuted),
                                      ),
                                    if (urduDosage.isNotEmpty || mealUrdu.isNotEmpty)
                                      urduPdfText(
                                        _processUrduText('$urduDosage ${mealUrdu.isNotEmpty ? '($mealUrdu)' : ''}').replaceAll(RegExp(r'مقدار\s*:?\s*'), 'مقدار - '),
                                        pw.TextStyle(font: urdu, fontSize: 10, color: tealDark, lineSpacing: 2),
                                      ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        );
                      }),
                  ],
                ),
              ),

              pw.Spacer(),

              // ── 4. Islamic Healing Supplication & Security Watermark ────────
              pw.Container(
                padding: const pw.EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                decoration: pw.BoxDecoration(
                  color: PdfColor.fromHex('#EAF4EE'),
                  borderRadius: const pw.BorderRadius.all(pw.Radius.circular(6)),
                  border: pw.Border.all(color: PdfColor.fromHex('#D2E8DC'), width: 0.8),
                ),
                child: pw.Row(
                  mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                  children: [
                    pw.Text(
                      'Free Humanitarian Healthcare  |  Non-Commercial Record',
                      style: pw.TextStyle(font: english, fontBold: _pdfBoldFont, fontSize: 8, color: textMuted),
                    ),
                    urduPdfText(
                      'اَللّٰهُمَّ يَا شَافِيَ الْأَمْرَاضِ',
                      pw.TextStyle(font: urdu, fontSize: 12, color: tealDark),
                    ),
                  ],
                ),
              ),

              pw.SizedBox(height: 8),

              // ── 5. Official Footer ──────────────────────────────────────────
              pw.Row(
                mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                children: [
                  pw.Text(
                    'Gulzar Madina Free Dispensary (${_titleCase(branchName)})',
                    style: pw.TextStyle(font: english, fontBold: _pdfBoldFont, fontSize: 8, fontWeight: pw.FontWeight.bold, color: textDark),
                  ),
                  pw.Text(
                    // Real branch numbers (the old line showed a made-up +92 300 0000000).
                    'www.gulzarmadina.com  |  Helpline: ${branchPhonesFor((data['branchId'] ?? branchName).toString()).take(2).join(', ')}',
                    style: pw.TextStyle(font: english, fontBold: _pdfBoldFont, fontSize: 8, color: textMuted),
                  ),
                ],
              ),
            ],
          );
        },
      ),
    );

    return pdf.save();
  }

  /// "25" → "25 Yrs"; "25 Years" / "6 Months" stay as they are (was "25 Years Yrs").
  static String _ageLabel(String age) {
    final a = age.trim();
    if (a.isEmpty || a == 'N/A') return 'N/A';
    return RegExp(r'^\d+(\.\d+)?$').hasMatch(a) ? '$a Yrs' : a;
  }

  /// Small grey label with the value under it (prescription header card).
  static pw.Widget _pdfField(pw.Font font, String label, String value, {bool big = false}) {
    return pw.Column(
      crossAxisAlignment: pw.CrossAxisAlignment.start,
      children: [
        pw.Text(label,
            style: pw.TextStyle(font: font, fontBold: _pdfBoldFont, fontSize: 6.5, letterSpacing: 0.6, color: PdfColor.fromHex('#66756E'))),
        pw.SizedBox(height: 2),
        pw.Text(value.trim().isEmpty ? '-' : value.trim(),
            style: pw.TextStyle(
                font: font,
                fontBold: _pdfBoldFont,
                fontSize: big ? 12 : 10,
                fontWeight: pw.FontWeight.bold,
                color: PdfColor.fromHex('#121E18'))),
      ],
    );
  }

  /// "JALAL PUR JATTAN" / "male" → "Jalal Pur Jattan" / "Male".
  static String _titleCase(String v) => v
      .trim()
      .split(RegExp(r'\s+'))
      .map((w) => w.isEmpty ? w : w[0].toUpperCase() + w.substring(1).toLowerCase())
      .join(' ');

  /// The doctor's name without a "Dr." in front (the label already says doctor).
  static String _doctorLabel(String name) {
    final n = name.trim().replaceFirst(RegExp(r'^(dr\.?|doctor)\s+', caseSensitive: false), '');
    return n.isEmpty ? '-' : n;
  }
  static pw.Widget _buildPdfMetaRow(pw.Font font, String label, String value, {bool isBoldValue = false}) {
    return pw.Row(
      crossAxisAlignment: pw.CrossAxisAlignment.start,
      children: [
        pw.Text(
          '$label: ',
          style: pw.TextStyle(font: font, fontSize: 8.5, color: PdfColor.fromHex('#64748B')),
        ),
        pw.Expanded(
          child: pw.Text(
            value,
            style: pw.TextStyle(
              font: font,
              fontSize: 8.5,
              fontWeight: isBoldValue ? pw.FontWeight.bold : pw.FontWeight.normal,
              color: PdfColor.fromHex('#0F172A'),
            ),
          ),
        ),
      ],
    );
  }
}
