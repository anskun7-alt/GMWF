import 'package:gmwf/utils/quiet_log.dart';
import 'dart:convert';

class CnicParsedResult {
  final String cnic;
  final String name;
  final String fatherName;

  /// Urdu name when the card shows both scripts ([name] is then English).
  final String nameUrdu;

  /// Date of birth as dd-mm-yyyy, or ''.
  final String dob;
  final String rawText;
  final bool isSuccess;

  const CnicParsedResult({
    required this.cnic,
    required this.name,
    this.nameUrdu = '',
    this.fatherName = '',
    this.dob = '',
    this.rawText = '',
    this.isSuccess = false,
  });

  factory CnicParsedResult.empty() => const CnicParsedResult(
        cnic: '',
        name: '',
        isSuccess: false,
      );
}

class CnicParserUtil {
  /// Format a 13-digit raw string (e.g. 3410112345671) into 34101-1234567-1
  static String formatCnic(String input) {
    final digits = input.replaceAll(RegExp(r'[^0-9]'), '');
    if (digits.length != 13) return input.trim();
    return '${digits.substring(0, 5)}-${digits.substring(5, 12)}-${digits.substring(12, 13)}';
  }

  /// Normalize CNIC to pure 13 digits for deduplication lookups
  static String normalizeCnic(String input) {
    return input.replaceAll(RegExp(r'[^0-9]'), '').trim();
  }

  /// Attempts to decode multi-format encoded QR/barcode payloads (Base64, Hex, URL, Delimited)
  static String decodeRawPayload(String input) {
    var text = input.trim();
    if (text.isEmpty) return text;

    // 1. Try URL decode
    try {
      if (text.contains('%')) {
        text = Uri.decodeComponent(text);
      }
    } catch (e, st) { logQuiet(e, st, 'cnic_parser_util#1'); }

    // 2. Try Base64 decode
    try {
      final cleanedB64 = text.replaceAll(RegExp(r'\s+'), '');
      if (cleanedB64.length % 4 == 0 && RegExp(r'^[A-Za-z0-9+/=]+$').hasMatch(cleanedB64)) {
        final decodedBytes = base64.decode(cleanedB64);
        final decodedStr = utf8.decode(decodedBytes, allowMalformed: true);
        if (decodedStr.contains('|') || RegExp(r'\d{13}').hasMatch(decodedStr)) {
          text = decodedStr;
        }
      }
    } catch (e, st) { logQuiet(e, st, 'cnic_parser_util#2'); }

    // 3. Try Hex string decode (e.g. 3334313031...)
    try {
      final cleanedHex = text.replaceAll(RegExp(r'[^0-9A-Fa-f]'), '');
      if (cleanedHex.length >= 26 && cleanedHex.length % 2 == 0) {
        final bytes = <int>[];
        for (int i = 0; i < cleanedHex.length; i += 2) {
          bytes.add(int.parse(cleanedHex.substring(i, i + 2), radix: 16));
        }
        final decodedHexStr = utf8.decode(bytes, allowMalformed: true);
        if (decodedHexStr.contains('|') || RegExp(r'\d{13}').hasMatch(decodedHexStr)) {
          text = decodedHexStr;
        }
      }
    } catch (e, st) { logQuiet(e, st, 'cnic_parser_util#3'); }

    return text;
  }

  /// Parses raw PDF417 / QR barcode string from Pakistani Smart CNIC (SNIC)
  static CnicParsedResult parsePdf417Barcode(String rawBarcodeData) {
    if (rawBarcodeData.trim().isEmpty) return CnicParsedResult.empty();

    // Text of the card front (photo reader / phone app), English or Urdu.
    if (looksLikeCardFront(rawBarcodeData)) {
      final front = parseCardFrontText(rawBarcodeData);
      if (front.isSuccess) return front;
    }
    rawBarcodeData = toAsciiDigits(rawBarcodeData);

    // Control characters (binary parts of a card code typed by a scanner)
    // become separators so they never end up inside a name.
    final text = decodeRawPayload(rawBarcodeData)
        .replaceAll(RegExp(r'[\x00-\x08\x0B\x0C\x0E-\x1F\x7F�]+'), '|');
    String cnic = '';
    String name = '';
    String fatherName = '';
    String dob = '';

    // Strategy 1: Delimited NADRA Smart CNIC barcode ('|', ';', '~', ',', '\t')
    final delimiterRegex = RegExp(r'[|;~,\t\r\n]+');
    if (delimiterRegex.hasMatch(text)) {
      final parts = text.split(delimiterRegex).map((p) => p.trim()).toList();
      final labelled = RegExp(r'^(father(?:\s*name)?|husband(?:\s*name)?|name|نام)\s*[:\-]\s*(.+)$', caseSensitive: false);
      var nextIsFather = false;
      for (final p in parts) {
        final digitsOnly = p.replaceAll(RegExp(r'[^0-9]'), '');
        final lab = labelled.firstMatch(p);
        final lower = p.toLowerCase();
        if (digitsOnly.length == 13 && cnic.isEmpty) {
          cnic = formatCnic(digitsOnly);
        } else if (lab != null && _isLikelyName(lab.group(2)!.trim())) {
          // "Name: ALI KHAN" / "Father Name: AHMED KHAN"
          final value = lab.group(2)!.trim().toUpperCase();
          final isParent = !lab.group(1)!.toLowerCase().startsWith('name') && lab.group(1) != 'نام';
          if (isParent) {
            if (fatherName.isEmpty) fatherName = value;
          } else if (name.isEmpty) {
            name = value;
          }
        } else if (lower.contains('father') || lower.contains('husband')) {
          nextIsFather = true; // a label line; the value follows
        } else if (nextIsFather && _isLikelyName(p)) {
          if (fatherName.isEmpty) fatherName = p.toUpperCase();
          nextIsFather = false;
        } else if (name.isEmpty && _isLikelyName(p)) {
          name = p.toUpperCase();
        } else if (fatherName.isEmpty && _isLikelyName(p)) {
          fatherName = p.toUpperCase();
        }
      }
      if (cnic.isNotEmpty) {
        return CnicParsedResult(
          cnic: cnic,
          name: name,
          fatherName: fatherName,
          dob: dob,
          rawText: text,
          isSuccess: true,
        );
      }
    }

    // Strategy 2: Regex 13-digit scan in raw text
    // No \b: a scanner may glue the number to letters ("ID3410112345671X").
    final cnicRegex = RegExp(r'(?<!\d)\d{5}[-–]?\d{7}[-–]?\d(?!\d)');
    final match = cnicRegex.firstMatch(text);
    if (match != null) {
      cnic = formatCnic(match.group(0)!);
    }

    // Extract name lines
    final lines = text.split(RegExp(r'[\r\n]+'));
    for (int i = 0; i < lines.length; i++) {
      final l = lines[i].trim();
      final lLower = l.toLowerCase();
      // "Name: ALI KHAN" on one line.
      final sameLine = RegExp(r'^(?:name|نام)\s*[:\-]\s*(.+)$', caseSensitive: false).firstMatch(l);
      if (sameLine != null && _isLikelyName(sameLine.group(1)!.trim())) {
        name = sameLine.group(1)!.trim().toUpperCase();
        break;
      }
      if ((lLower.contains('name') || lLower.contains('نام')) && !lLower.contains('father') && i + 1 < lines.length) {
        final nextLine = lines[i + 1].trim();
        if (_isLikelyName(nextLine)) {
          name = nextLine.toUpperCase();
          break;
        }
      }
    }

    return CnicParsedResult(
      cnic: cnic,
      name: name,
      fatherName: fatherName,
      dob: dob,
      rawText: text,
      isSuccess: cnic.isNotEmpty,
    );
  }

  /// Parses raw text extracted from OCR camera stream or barcode scanner
  static CnicParsedResult extractCnicAndNameFromOcr(String ocrText) {
    return parsePdf417Barcode(ocrText);
  }

  /// Urdu (۰–۹) and Arabic (٠–٩) digits → 0–9.
  static String toAsciiDigits(String input) {
    final b = StringBuffer();
    for (final r in input.runes) {
      if (r >= 0x06F0 && r <= 0x06F9) {
        b.writeCharCode(0x30 + r - 0x06F0);
      } else if (r >= 0x0660 && r <= 0x0669) {
        b.writeCharCode(0x30 + r - 0x0660);
      } else {
        b.writeCharCode(r);
      }
    }
    return b.toString();
  }

  static bool hasUrdu(String s) => RegExp('[؀-ۿ]').hasMatch(s);

  // Card-front labels, English and Urdu. Father / husband come before "name"
  // because "Father Name" and «والد کا نام» also contain "name" / «نام».
  static const _fatherLabels = [
    'father name', 'fathers name', "father's name", 'husband name', "husband's name", 'father', 'husband',
    'والد کا نام', 'ولدیت', 'شوہر کا نام', 'والد', 'شوہر',
  ];
  static const _nameLabels = ['name', 'نام'];
  static const _cnicLabels = ['identity number', 'identity no', 'cnic no', 'cnic', 'شناختی کارڈ نمبر', 'شناختی نمبر', 'شناختی کارڈ'];
  static const _dobLabels = ['date of birth', 'birth date', 'تاریخ پیدائش'];
  static const _otherLabels = [
    'gender', 'country of stay', 'date of issue', 'date of expiry', 'holder', 'signature', 'جنس', 'تاریخ اجراء', 'تاریخ تنسیخ', 'پتہ',
  ];

  /// Which label a line starts with, and the text after it (may be empty).
  static (String kind, String rest)? _labelOf(String line) {
    final lower = line.toLowerCase().trim();
    String? hit(List<String> labels) {
      for (final l in labels) {
        if (lower.startsWith(l)) return l;
      }
      return null;
    }

    for (final (kind, labels) in [
      ('father', _fatherLabels),
      ('cnic', _cnicLabels),
      ('dob', _dobLabels),
      ('other', _otherLabels),
      ('name', _nameLabels),
    ]) {
      final l = hit(labels);
      if (l != null) {
        final rest = line.trim().substring(l.length).replaceFirst(RegExp(r'^\s*[:\-–/]?\s*'), '').trim();
        return (kind, rest);
      }
    }
    return null;
  }

  /// Reads the text of the FRONT of a CNIC (from a photo reader, or copied
  /// from a phone app such as Google Lens): name, father / husband name,
  /// CNIC number and date of birth, with English or Urdu labels. Returns
  /// isSuccess = false when it finds no CNIC number.
  static CnicParsedResult parseCardFrontText(String raw) {
    final text = toAsciiDigits(raw);
    final lines = text.split(RegExp(r'[\r\n|]+')).map((l) => l.trim()).where((l) => l.isNotEmpty).toList();

    String nameEn = '', nameUr = '', father = '', dob = '', cnic = '';
    void putName(String v) {
      v = v.trim();
      if (!_isLikelyName(v)) return;
      if (hasUrdu(v)) {
        if (nameUr.isEmpty) nameUr = v;
      } else if (nameEn.isEmpty) {
        nameEn = v.toUpperCase();
      }
    }

    void apply(String kind, String v) => _applyField(kind, v, putName, (x) => father = father.isEmpty ? x : father,
        (x) => dob = dob.isEmpty ? x : dob, (x) => cnic = cnic.isEmpty ? x : cnic);

    // Labels seen on their own line, waiting for their value. A photo reader
    // often gives two labels side by side first ("Identity Number", "Date of
    // Birth") and then both values, so a value goes to the first waiting
    // label it fits (13 digits → CNIC, a date → birth date, a name → name).
    final pending = <String>[];
    // New cards print the Urdu name right under the English one, with no
    // label of its own (2026-12-08): an Urdu name line straight after the
    // English name is the Urdu name.
    var justReadEnglishName = false;
    for (final line in lines) {
      if (justReadEnglishName) {
        justReadEnglishName = false;
        if (nameUr.isEmpty && hasUrdu(line) && _labelOf(line) == null && _isLikelyName(line.trim())) {
          nameUr = line.trim();
          continue;
        }
      }
      final hadEnglishName = nameEn.isNotEmpty;
      final lab = _labelOf(line);
      if (lab != null) {
        _handleLabel(lab, pending, apply);
        justReadEnglishName = !hadEnglishName && nameEn.isNotEmpty;
        continue;
      }
      if (pending.isEmpty) continue;
      final used = _handleValue(line, pending, apply);
      justReadEnglishName = !hadEnglishName && nameEn.isNotEmpty;
      if (!used) {
        final other = pending.indexOf('other');
        if (other >= 0) pending.removeAt(other); // e.g. "Pakistan" for "Country of Stay"
      }
    }

    if (cnic.isEmpty) {
      // Photo readers often put spaces inside the number.
      final m = RegExp(r'(?<!\d)\d{5}\s*[-–]?\s*\d{7}\s*[-–]?\s*\d(?!\d)').firstMatch(text);
      if (m != null) cnic = formatCnic(m.group(0)!);
    }

    if (dob.isEmpty) dob = _earliestDate(text);

    return CnicParsedResult(
      cnic: cnic,
      name: nameEn.isNotEmpty ? nameEn : nameUr,
      nameUrdu: nameEn.isNotEmpty ? nameUr : '',
      fatherName: father,
      dob: dob,
      rawText: text,
      isSuccess: cnic.isNotEmpty,
    );
  }

  /// A label line: two labels printed side by side come as one line
  /// ("Identity Number Date of Birth", "Date of Issue Date of Expiry"); each
  /// one waits for its value (the second one was lost before, so the birth
  /// date was never found on new cards). The last label takes the rest of the
  /// line when there is any.
  static void _handleLabel((String, String) lab, List<String> pending, void Function(String, String) apply) {
    var (kind, rest) = lab;
    final waiting = <String>[];
    while (true) {
      final next = rest.isEmpty ? null : _labelOf(rest);
      if (rest.isEmpty || next != null) {
        waiting.add(kind);
        if (next == null) break;
        (kind, rest) = next;
      } else {
        break;
      }
    }
    pending.addAll(waiting);
    if (rest.isNotEmpty) apply(kind, rest);
    while (pending.length > 4) {
      pending.removeAt(0);
    }
  }

  /// A value line may carry the values of two side-by-side labels
  /// ("34603-7419068-3 24.04.2002"): every waiting label it fits takes its
  /// part (a name line only one). Returns whether any label took it.
  static bool _handleValue(String line, List<String> pending, void Function(String, String) apply) {
    var used = false;
    for (final k in List<String>.of(pending)) {
      if (k == 'other' || !_fits(k, line)) continue;
      if ((k == 'name' || k == 'father') && used) continue;
      pending.remove(k);
      apply(k, line);
      used = true;
      if (k == 'name' || k == 'father') break;
    }
    return used;
  }

  static final _dateRe = RegExp(r'(\d{1,2})[.\-/ ](\d{1,2})[.\-/ ](\d{4})');

  /// The 13 CNIC digits in [value]: the whole value when it holds exactly 13
  /// digits, else a 5-7-1 group inside it (a line that also holds a date).
  static String? _cnicIn(String value) {
    final all = value.replaceAll(RegExp(r'[^0-9]'), '');
    if (all.length == 13) return all;
    final m = RegExp(r'(?<!\d)\d{5}\s*[-–]\s*\d{7}\s*[-–]\s*\d(?!\d)').firstMatch(value) ??
        RegExp(r'(?<![\d.\-/])\d{13}(?![\d.\-/])').firstMatch(value);
    return m?.group(0)!.replaceAll(RegExp(r'[^0-9]'), '');
  }

  /// Birth date when its label was not read (2026-12-08: phones found the
  /// CNIC and names but no birth date; old cards print the label in Urdu
  /// only). A card holds birth, issue and expiry dates; birth is always the
  /// earliest. Only real dates (day 1–31, month 1–12, year 1900…this year).
  static String _earliestDate(String text) {
    DateTime? best;
    String out = '';
    final thisYear = DateTime.now().year;
    for (final m in RegExp(r'(?<!\d)(\d{1,2})[.\-/ ](\d{1,2})[.\-/ ](\d{4})(?!\d)').allMatches(text)) {
      final d = int.parse(m.group(1)!), mo = int.parse(m.group(2)!), y = int.parse(m.group(3)!);
      if (d < 1 || d > 31 || mo < 1 || mo > 12 || y < 1900 || y > thisYear) continue;
      final dt = DateTime(y, mo, d);
      if (best == null || dt.isBefore(best)) {
        best = dt;
        out = '${m.group(1)!.padLeft(2, '0')}-${m.group(2)!.padLeft(2, '0')}-${m.group(3)}';
      }
    }
    return out;
  }

  /// Whether [value] can be the value of a [kind] label.
  static bool _fits(String kind, String value) {
    switch (kind) {
      case 'cnic':
        return _cnicIn(value) != null;
      case 'dob':
        return _dateRe.hasMatch(value);
      case 'name':
      case 'father':
        return _isLikelyName(value.trim());
    }
    return false;
  }

  static void _applyField(
    String kind,
    String value,
    void Function(String) putName,
    void Function(String) putFather,
    void Function(String) putDob,
    void Function(String) putCnic,
  ) {
    switch (kind) {
      case 'name':
        putName(value);
      case 'father':
        if (_isLikelyName(value)) putFather(hasUrdu(value) ? value.trim() : value.trim().toUpperCase());
      case 'cnic':
        final d = _cnicIn(value);
        if (d != null) putCnic(formatCnic(d));
      case 'dob':
        final m = _dateRe.firstMatch(value);
        if (m != null) {
          putDob('${m.group(1)!.padLeft(2, '0')}-${m.group(2)!.padLeft(2, '0')}-${m.group(3)}'); // dd-mm-yyyy
        }
    }
  }

  /// True when [text] looks like the printed front of a card (has a label
  /// such as "Name" / «نام» / "Identity Number") rather than a barcode code.
  static bool looksLikeCardFront(String text) {
    for (final line in toAsciiDigits(text).split(RegExp(r'[\r\n|]+'))) {
      final lab = _labelOf(line);
      if (lab != null && lab.$1 != 'other') return true;
    }
    return false;
  }

  static bool _isLikelyName(String input) {
    if (input.length < 3 || input.length > 60) return false;
    // Only letters (English or Urdu), spaces, dots, apostrophes and hyphens,
    // with at least 3 letters. Scanned card codes also hold dates, numbers
    // and unreadable bytes; none of those may be taken as a name.
    if (!RegExp(r"^[A-Za-z؀-ۿ .'\-]+$").hasMatch(input)) return false;
    if (RegExp(r'[A-Za-z؀-ۿ]').allMatches(input).length < 3) return false;
    // Skip common label keywords
    final lower = input.toLowerCase();
    if (lower.contains('pakistan') ||
        lower.contains('identity') ||
        lower.contains('card') ||
        lower.contains('father') ||
        lower.contains('gender') ||
        lower.contains('date') ||
        lower.contains('islamic republic') ||
        lower == 'name' ||
        lower == 'male' ||
        lower == 'female') {
      return false;
    }
    return true;
  }
}
