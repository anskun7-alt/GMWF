import 'package:gmwf/utils/quiet_log.dart';
import 'dart:convert';
import 'package:flutter/foundation.dart' show visibleForTesting;

class CnicParsedResult {
  final String cnic;
  final String name;
  final String fatherName;

  /// Urdu name when the card shows both scripts ([name] is then English).
  final String nameUrdu;

  /// Father's / husband's name in Urdu, when the app read it from the card.
  final String fatherNameUrdu;

  /// Date of birth as dd-mm-yyyy, or ''.
  final String dob;
  final String rawText;
  final bool isSuccess;

  /// Phone written on a card copy, when the reader already picked one
  /// (camera: the number seen most often over several stills). Empty = look
  /// in [rawText] with [CnicParserUtil.readMobile].
  final String phone;
  final MobileProblem phoneProblem;

  /// Other CNIC numbers the reader got from the same picture (comma
  /// separated). Not empty = two reads of one card disagree on a digit, so
  /// the number must be compared with the card before it is saved.
  final String cnicDoubt;

  const CnicParsedResult({
    required this.cnic,
    required this.name,
    this.nameUrdu = '',
    this.fatherNameUrdu = '',
    this.fatherName = '',
    this.dob = '',
    this.rawText = '',
    this.isSuccess = false,
    this.phone = '',
    this.phoneProblem = MobileProblem.none,
    this.cnicDoubt = '',
  });

  factory CnicParsedResult.empty() => const CnicParsedResult(
        cnic: '',
        name: '',
        isSuccess: false,
      );
}

/// How a phone number written on a card copy was read.
enum MobileProblem {
  none, // read cleanly (still confirmed with the person)
  doubtful, // some digits were unclear and guessed
  overlap, // written over the name / date of birth: those may be wrong too
  unclear, // an 03… number is there but could not be read in full
  several, // more than one different number: none taken
}

class MobileRead {
  const MobileRead({required this.phone, this.problem = MobileProblem.none});
  final String phone;
  final MobileProblem problem;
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

  /// Edit distance (small words only).
  static int _lev(String a, String b) {
    var prev = List<int>.generate(b.length + 1, (i) => i);
    for (var i = 1; i <= a.length; i++) {
      final cur = List<int>.filled(b.length + 1, 0)..[0] = i;
      for (var j = 1; j <= b.length; j++) {
        final cost = a[i - 1] == b[j - 1] ? 0 : 1;
        cur[j] = [prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + cost].reduce((x, y) => x < y ? x : y);
      }
      prev = cur;
    }
    return prev[b.length];
  }

  /// Misreads of the printed label "Name" (2026-12-10: the father name was
  /// filled as "NANE" / "nan": "Father Nane" was taken as label "Father" +
  /// value "Nane").
  static const _nameMisreads = {'nan', 'nam', 'nme', 'nae', 'nane', 'narne', 'naine', 'mame', 'nama', 'namc', 'narme', 'nanne'};

  static bool _nameLike(String w) {
    final l = w.toLowerCase().replaceAll(RegExp(r'[^a-z]'), '');
    if (l == 'name' || _nameMisreads.contains(l)) return true;
    return l.length >= 4 && l.length <= 5 && (l.startsWith('n') || l.startsWith('m')) && _lev(l, 'name') <= 1;
  }

  static bool _fatherLike(String w) {
    final l = w.toLowerCase().replaceAll(RegExp(r'[^a-z]'), '');
    return l.length >= 5 && l.length <= 7 && _lev(l, 'father') <= 1;
  }

  static bool _husbandLike(String w) {
    final l = w.toLowerCase().replaceAll(RegExp(r'[^a-z]'), '');
    return l.length >= 6 && l.length <= 8 && _lev(l, 'husband') <= 1;
  }

  /// Puts misread label words right ("Fathcr Nane" → "Father Name", a line
  /// "Nane" alone → "Name"). Only label positions are touched: the first one
  /// or two words of a line.
  @visibleForTesting
  static String fixLabelTypos(String line) {
    final words = line.trim().split(RegExp(r'\s+'));
    if (words.isEmpty || words.first.isEmpty) return line;
    final first = words.first;
    if (_fatherLike(first) || _husbandLike(first)) {
      words[0] = _fatherLike(first) ? 'Father' : 'Husband';
      if (words.length > 1 && _nameLike(words[1])) words[1] = 'Name';
      return words.join(' ');
    }
    if (words.length == 1 && _nameLike(first)) return 'Name';
    // "Date of Barth", "Gate of Lapiry", "Country of Stzy" (photocopies).
    if (words.length >= 3 && words[1].toLowerCase() == 'of') {
      final w0 = words[0].toLowerCase().replaceAll(RegExp(r'[^a-z]'), '');
      final w2 = words[2].toLowerCase().replaceAll(RegExp(r'[^a-z]'), '');
      if (w0.length >= 3 && _lev(w0, 'date') <= 1) {
        String? best;
        var bestD = 3;
        for (final c in const ['birth', 'issue', 'expiry']) {
          final d = _lev(w2, c);
          if (d < bestD) {
            bestD = d;
            best = c;
          }
        }
        if (best != null) return ['Date', 'of', best, ...words.skip(3)].join(' ');
      }
      if (w0.length >= 5 && _lev(w0, 'country') <= 2) return ['Country', 'of', 'Stay', ...words.skip(3)].join(' ');
    }
    return line;
  }

  /// Junk a photo reader puts around words on a copy (quotes, ©, ~, dashes,
  /// dots, colons): taken off both ends of a line.
  static final _edgeJunk = RegExp(
      '^[\\s"\'“”‘’`~©®°•·*=_\\-–—:;.,!?<>«»()\\[\\]{}|/\\\\]+'
      '|[\\s"\'“”‘’`~©®°•·*=_\\-–—:;.,!?<>«»()\\[\\]{}|/\\\\]+\$');

  static String _trimJunk(String line) => line.replaceAll(_edgeJunk, '');

  /// CNIC numbers read with look-alike letters inside ("34201-262975E-1"):
  /// within a 5-7-1 group with its dashes, letters a reader confuses with
  /// digits become those digits, when at least 10 of the 13 are real digits.
  /// A wrong DIGIT cannot be found this way, so the CNIC is always checked.
  @visibleForTesting
  static String fixCnicLookAlikes(String text) {
    const map = {
      'O': '0', 'o': '0', 'D': '0', 'Q': '0', 'l': '1', 'I': '1', 'i': '1', '|': '1', 'Z': '2', 'z': '2',
      'S': '5', 's': '5', 'G': '6', 'b': '6', 'B': '8', 'E': '8', 'g': '9', 'q': '9',
    };
    const c = r'[0-9OoDQlIi|ZzSsGbBEgq]';
    final rx = RegExp('(?<![A-Za-z0-9])($c{5})\\s*[-–]\\s*($c{7})\\s*[-–]\\s*($c)(?![A-Za-z0-9])');
    return text.replaceAllMapped(rx, (m) {
      final all = '${m[1]}${m[2]}${m[3]}';
      if (RegExp(r'[0-9]').allMatches(all).length < 10) return m[0]!;
      String fix(String g) => g.split('').map((x) => map[x] ?? x).join();
      return '${fix(m[1]!)}-${fix(m[2]!)}-${fix(m[3]!)}';
    });
  }

  /// A value that is only label words / their misreads: never a name.
  static bool _isLabelJunk(String v) {
    final words = v.trim().split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
    if (words.isEmpty) return true;
    return words.every((w) => _nameLike(w) || _fatherLike(w) || _husbandLike(w));
  }

  /// Drops a misread "Name" left in front of a father / husband name
  /// ("Nane Muhammad Suleman" → "Muhammad Suleman").
  static String _dropLeadingLabel(String v) {
    final words = v.trim().split(RegExp(r'\s+'));
    while (words.length > 1 && (_nameLike(words.first) || _fatherLike(words.first))) {
      words.removeAt(0);
    }
    return words.join(' ');
  }

  /// Which label a line starts with, and the text after it (may be empty).
  static (String kind, String rest)? _labelOf(String line) {
    line = fixLabelTypos(line);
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

  /// A Pakistani mobile number in read text (2026-12-09: sometimes written by
  /// hand on the card copy): `03xxxxxxxxx`, also written with spaces / dashes
  /// or as +92 3xx…. Inside a run of digits the letters a reader often sees
  /// for handwritten digits are taken as digits (O/o/D → 0, l/I/| → 1, S → 5,
  /// B → 8, Z → 2). Returns 11 digits, or '' when none or more than one
  /// different number is found (never a guess between two).
  static String findMobile(String raw) => readMobile(raw).phone;

  /// [findMobile] with how sure the read is (user, 2026-12-09: the number is
  /// written by hand, always starts with 03, and is often written OVER the
  /// name or the date of birth; "if it is not properly read, warn").
  /// The card's own CNIC and dates are taken out of each line first, so a
  /// number written across them is still found.
  static MobileRead readMobile(String raw) {
    final text = toAsciiDigits(raw);
    final found = <String>{};
    var guessed = false; // letters had to be read as digits
    var overlap = false; // written on a line with card text
    var fragment = false; // an 03… number is there but not readable in full
    const dig = '0-9OoDlI|SBZ';
    final cnicRx = RegExp(r'(?<!\d)\d{5}\s*[-–]?\s*\d{7}\s*[-–]?\s*\d(?!\d)');
    final dateRx = RegExp(r'(?<!\d)\d{1,2}\s*[./\-]\s*\d{1,2}\s*[./\-]\s*(?:19|20)\d{2}(?!\d)');
    for (final line in text.split(RegExp(r'[\r\n]+'))) {
      final cleaned = line.replaceAll(cnicRx, '  ').replaceAll(dateRx, '  ');
      // Spaces / dashes inside a number go; a number must stand on its own.
      final squeezed = cleaned.replaceAll(RegExp('(?<=[$dig])[ \\t\\-–.]+(?=[$dig])'), '');
      for (final m in RegExp('(?<![$dig])\\+?[$dig]{7,14}(?![$dig])').allMatches(squeezed)) {
        final whole = m.group(0)!.replaceAll('+', '');
        final realDigits = whole.replaceAll(RegExp(r'[^0-9]'), '').length;
        // A word ("Sohail", "Iqbal") is mostly letters: never a number.
        if (realDigits < 5 || realDigits * 2 < whole.length) continue;
        String toDigits(String t) {
          var d = t
              .replaceAll(RegExp(r'[OoD]'), '0')
              .replaceAll(RegExp(r'[lI|]'), '1')
              .replaceAll('S', '5')
              .replaceAll('B', '8')
              .replaceAll('Z', '2');
          if (d.startsWith('92') && d.length == 12) d = '0${d.substring(2)}';
          if (d.length == 10 && d.startsWith('3')) d = '0$d';
          return d;
        }

        // The first letter of a word written right after / before the
        // number ("…4567 Zeeshan") joins it: try without letters at the ends.
        final valid = RegExp(r'^03\d{9}$');
        var token = whole;
        var d = toDigits(token);
        for (final t in [
          whole.replaceFirst(RegExp(r'[A-Za-z|]+$'), ''),
          whole.replaceFirst(RegExp(r'^[A-Za-z|]+'), ''),
          whole.replaceFirst(RegExp(r'[A-Za-z|]+$'), '').replaceFirst(RegExp(r'^[A-Za-z|]+'), ''),
        ]) {
          if (valid.hasMatch(d)) break;
          if (t.isNotEmpty && valid.hasMatch(toDigits(t))) {
            token = t;
            d = toDigits(t);
            overlap = true; // touching another word: written over the card text
          }
        }
        if (valid.hasMatch(d)) {
          found.add(d);
          if (realDigits < token.length) guessed = true;
          // Other words left on the same line (a name, a label) or a card
          // number / date taken out of it: written over the card's text.
          final rest = squeezed.replaceFirst(m.group(0)!, ' ');
          if (cleaned != line || RegExp(r'[A-Za-z؀-ۿ]{3,}').hasMatch(rest)) overlap = true;
        } else if (d.startsWith('03')) {
          fragment = true; // 03… with digits missing / extra
        }
      }
    }
    if (found.length > 1) return const MobileRead(phone: '', problem: MobileProblem.several);
    if (found.isEmpty) return MobileRead(phone: '', problem: fragment ? MobileProblem.unclear : MobileProblem.none);
    return MobileRead(
      phone: found.first,
      problem: guessed || fragment
          ? MobileProblem.doubtful
          : overlap
              ? MobileProblem.overlap
              : MobileProblem.none,
    );
  }

  /// Reads the text of the FRONT of a CNIC (from a photo reader, or copied
  /// from a phone app such as Google Lens): name, father / husband name,
  /// CNIC number and date of birth, with English or Urdu labels. Returns
  /// isSuccess = false when it finds no CNIC number.
  /// Line the photo reader adds when its reads of one card gave different
  /// CNIC numbers: "CNIC-ALSO-READ-AS: 34201-0000000-0".
  static const cnicDoubtLabel = 'CNIC-ALSO-READ-AS:';

  /// Lines the photo reader adds for the Urdu it read from the card itself
  /// (the Urdu line reader): "URDU-NAME: محمد انس".
  static const urduNameLabel = 'URDU-NAME:';
  static const urduFatherLabel = 'URDU-FATHER:';

  static CnicParsedResult parseCardFrontText(String raw) {
    final doubts = <String>{};
    var readUrduName = '', readUrduFather = '';
    raw = raw.split('\n').where((l) {
      final t = l.trim();
      if (t.startsWith(urduNameLabel)) {
        if (readUrduName.isEmpty) readUrduName = t.substring(urduNameLabel.length).trim();
        return false;
      }
      if (t.startsWith(urduFatherLabel)) {
        if (readUrduFather.isEmpty) readUrduFather = t.substring(urduFatherLabel.length).trim();
        return false;
      }
      if (!l.trim().startsWith(cnicDoubtLabel)) return true;
      for (final m in RegExp(r'\d{5}-\d{7}-\d').allMatches(l)) {
        doubts.add(m.group(0)!);
      }
      return false;
    }).join('\n');
    final text = fixLostDateDot(fixCnicLookAlikes(toAsciiDigits(raw)));
    final lines =
        text.split(RegExp(r'[\r\n|]+')).map((l) => _trimJunk(l.trim())).where((l) => l.isNotEmpty).toList();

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
        // "Date of Issue" / "Date of Expiry" reached with the birth date
        // still not found: the dates after them are not the birth date
        // (2026-12-22: the issue date was saved as the date of birth).
        if (lab.$1 == 'other' && RegExp(r'issue|expiry|اجراء|تنسیخ', caseSensitive: false).hasMatch(line)) {
          pending.remove('dob');
        }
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

    if (nameEn.isEmpty && nameUr.isEmpty) {
      // Copies: the "Name" label is often lost; the name is then the first
      // name-like line of two or more words right under the card's title
      // (within a few lines, and before any other label).
      var title = -1;
      for (var i = 0; i < lines.length; i++) {
        final l = lines[i].toLowerCase();
        if (title < 0) {
          // Not the BACK of the card ("Registrar General of Pakistan": the
          // lines after it are an address or noise, never the name).
          if (l.contains('registrar')) break;
          if (l.contains('identity card') || l.contains('pakistan')) title = i;
          continue;
        }
        if (i - title > 6) break;
        final lab = _labelOf(lines[i]);
        if (lab != null && lab.$1 != 'name') break;
        if (lab != null) continue;
        final v = lines[i];
        if (v.split(RegExp(r'\s+')).length >= 2 && !hasUrdu(v) && _isLikelyName(v)) {
          nameEn = v.toUpperCase();
          break;
        }
      }
    }

    if (cnic.isEmpty) {
      // Photo readers often put spaces inside the number.
      final m = RegExp(r'(?<!\d)\d{5}\s*[-–]?\s*\d{7}\s*[-–]?\s*\d(?!\d)').firstMatch(text);
      if (m != null) cnic = formatCnic(m.group(0)!);
    }

    if (dob.isEmpty) dob = _earliestDate(text);

    if (nameUr.isEmpty) nameUr = readUrduName;
    // The father's name in Urdu: its own field beside an English one; the
    // only father's name when the card gave no English one.
    final fatherUr = hasUrdu(father) ? '' : readUrduFather;
    if (father.isEmpty && readUrduFather.isNotEmpty) father = readUrduFather;

    return CnicParsedResult(
      cnic: cnic,
      name: nameEn.isNotEmpty ? nameEn : nameUr,
      nameUrdu: nameEn.isNotEmpty ? nameUr : '',
      fatherName: father,
      fatherNameUrdu: father == readUrduFather ? '' : fatherUr,
      dob: dob,
      rawText: text,
      isSuccess: cnic.isNotEmpty,
      cnicDoubt: (doubts..remove(cnic)).join(', '),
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

  /// A date whose reader lost one dot: "24.042002" / "2404.2002" →
  /// "24.04.2002". Only 8 digits standing alone with one separator.
  static String fixLostDateDot(String text) => text
      .replaceAllMapped(RegExp(r'(?<![\d.\-/])(\d{2})[.\-/](\d{2})(\d{4})(?![\d.\-/])'), (m) => '${m[1]}.${m[2]}.${m[3]}')
      .replaceAllMapped(RegExp(r'(?<![\d.\-/])(\d{2})(\d{2})[.\-/](\d{4})(?![\d.\-/])'), (m) => '${m[1]}.${m[2]}.${m[3]}');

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
        // A real date in the past only ("24 23.2032" is a misread expiry).
        final m = _dateRe.firstMatch(value);
        if (m == null) return false;
        final d = int.parse(m.group(1)!), mo = int.parse(m.group(2)!), y = int.parse(m.group(3)!);
        return d >= 1 && d <= 31 && mo >= 1 && mo <= 12 && y >= 1900 && y <= DateTime.now().year;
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
        final v = _dropLeadingLabel(value);
        if (_isLikelyName(v)) putFather(hasUrdu(v) ? v.trim() : v.trim().toUpperCase());
      case 'cnic':
        final d = _cnicIn(value);
        if (d != null) putCnic(formatCnic(d));
      case 'dob':
        final m = _dateRe.firstMatch(value);
        if (m != null && _fits('dob', value)) {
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
    // Junk from copies ("LN od", "ty"): an English name has a word of 3+ letters.
    if (!hasUrdu(input) && !input.split(RegExp(r'[\s.\-]+')).any((w) => w.replaceAll("'", '').length >= 3)) {
      return false;
    }
    if (!hasUrdu(input) && _isLabelJunk(input)) return false; // "Nane", "Father Nane"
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
