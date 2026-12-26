// Reads one line of printed Urdu (Nastaliq) from a picture: the Urdu name and
// father's name on a CNIC. Works offline on Windows, Android and the web: the
// reader file is part of the app (assets/models/urdu_lines.onnx, 25 MB).
//
// The reader is UTRNet-Small (Rahman, Ghosh, Arora: "UTRNet: High-Resolution
// Urdu Text Recognition In Printed Documents", ICDAR 2023), licence CC BY-NC
// 4.0 (non-commercial use, credit kept in assets/models/README.md).
//
// Measured 2026-12-22 on the user's card pictures: «محمد انس», «محمد سلیمان»,
// «سلیم ناصر» read right; a name under a punch hole in a photocopy did not.
// A read is a suggestion: the form marks it "check".
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_onnxruntime/flutter_onnxruntime.dart';
import 'package:image/image.dart' as img;

import '../utils/quiet_log.dart';

class UrduLineReader {
  static const modelAsset = 'assets/models/urdu_lines.onnx';
  static const charsAsset = 'assets/models/urdu_lines_chars.txt';

  /// The picture size the reader takes: a line 32 high, up to 400 wide.
  static const lineHeight = 32, lineWidth = 400;

  static OrtSession? _session;
  static Future<OrtSession?>? _opening;
  static String? _chars;
  static bool _failed = false;

  /// Switched off in tests (no reader engine there).
  @visibleForTesting
  static bool disabledForTests = false;

  /// For tests: stands in for the reader engine.
  @visibleForTesting
  static Future<String> Function(Float32List tensor)? readOverride;

  static bool get isAvailable => !_failed && !disabledForTests;

  static Future<OrtSession?> _open() {
    final s = _session;
    if (s != null) return Future.value(s);
    return _opening ??= () async {
      try {
        _chars = await rootBundle.loadString(charsAsset);
        // Web: the file is served under assets/, and opened by its address.
        return _session = kIsWeb
            ? await OnnxRuntime().createSession('assets/$modelAsset')
            : await OnnxRuntime().createSessionFromAsset(modelAsset);
      } catch (e, st) {
        // No engine on this device, or the file is missing: no Urdu read.
        _failed = true;
        logQuiet(e, st, 'urdu_line_reader#open');
        return null;
      } finally {
        _opening = null;
      }
    }();
  }

  /// Loads the reader early (camera opening), so the first card does not wait.
  static void warmUp() {
    if (isAvailable && readOverride == null) _open().ignore();
  }

  /// The text of one line, from [tensorOf]. '' when nothing could be read.
  static Future<String> read(Float32List tensor) async {
    if (disabledForTests) return '';
    final fake = readOverride;
    if (fake != null) return fake(tensor);
    if (_failed) return '';
    try {
      final s = await _open();
      if (s == null) return '';
      final input = await OrtValue.fromList(tensor, [1, 1, lineHeight, lineWidth]);
      Map<String, OrtValue> out = const {};
      try {
        out = await s.run({s.inputNames.first: input});
        final scores = out.values.first;
        final shape = scores.shape; // [1, steps, classes]
        final flat = await scores.asFlattenedList();
        return decode(flat, shape.last, _chars!);
      } finally {
        await input.dispose();
        for (final v in out.values) {
          await v.dispose();
        }
      }
    } catch (e, st) {
      logQuiet(e, st, 'urdu_line_reader#read');
      return '';
    }
  }

  /// A name read from several cuts of the same line ([tensorOf] each).
  ///
  /// [english]: the same person's name in English from the same card. The
  /// Urdu read is kept only when it is the same name (see [sameName]); the
  /// cut that fits is taken. A poor card then gives no Urdu name, never a
  /// wrong one (2026-12-23). With no English name to compare with (old
  /// Urdu-only cards), two cuts must agree.
  static Future<String> readName(List<Float32List> cuts, {String english = ''}) async {
    final reads = <String>[];
    final check = skeletonOfEnglish(english).length >= 3;
    for (final c in cuts) {
      final t = cleanName(await read(c));
      if (t.isEmpty) continue;
      if (check && sameName(t, english)) return t;
      reads.add(t);
    }
    if (check || reads.length < 2) return '';
    final agreed = pickAgreed(reads);
    String key(String s) => s.replaceAll(' ', '');
    return reads.where((r) => key(r) == key(agreed)).length >= 2 ? agreed : '';
  }

  /// The consonants of an Urdu name as plain letters, in order: letters that
  /// English writes the same way are one letter (س ص ث = s, ک ق خ = k…),
  /// vowels, «ہ ح ع و ی» and doubled letters are left out.
  @visibleForTesting
  static String skeletonOfUrdu(String s) {
    const map = {
      'ب': 'b', 'پ': 'p', 'ت': 't', 'ط': 't', 'ٹ': 't', 'ث': 's', 'س': 's', 'ص': 's', 'ش': 's',
      'ج': 'j', 'چ': 'c', 'خ': 'k', 'ک': 'k', 'ك': 'k', 'ق': 'k', 'د': 'd', 'ڈ': 'd',
      'ذ': 'z', 'ز': 'z', 'ض': 'z', 'ظ': 'z', 'ژ': 'z', 'ر': 'r', 'ڑ': 'r', 'غ': 'g', 'گ': 'g',
      'ف': 'f', 'ل': 'l', 'م': 'm', 'ن': 'n', 'ں': 'n',
    };
    return _squeeze(s.split('').map((ch) => map[ch] ?? '').join());
  }

  /// The same for a name written in English ("Muhammad Suleman" = mmdslmn).
  @visibleForTesting
  static String skeletonOfEnglish(String s) {
    var t = s.toLowerCase().replaceAll(RegExp('[^a-z]'), '');
    for (final (from, to) in const [('kh', 'k'), ('gh', 'g'), ('sh', 's'), ('ch', 'c'), ('th', 't'), ('ph', 'f'), ('zh', 'z')]) {
      t = t.replaceAll(from, to);
    }
    t = t.replaceAll('q', 'k').replaceAll('c', 'c').replaceAll('x', 'ks');
    return _squeeze(t.replaceAll(RegExp('[aeiouywvh]'), ''));
  }

  static String _squeeze(String s) {
    final b = StringBuffer();
    for (var i = 0; i < s.length; i++) {
      if (i == 0 || s[i] != s[i - 1]) b.write(s[i]);
    }
    return b.toString();
  }

  /// Whether [urdu] and [english] are the same name: the same consonants in
  /// the same order; one letter may differ in a name of 7 or more.
  static bool sameName(String urdu, String english) {
    final a = skeletonOfUrdu(urdu), b = skeletonOfEnglish(english);
    if (a.length < 2 || b.length < 2) return false;
    return _distance(a, b) <= b.length ~/ 7;
  }

  static int _distance(String a, String b) {
    var prev = List<int>.generate(b.length + 1, (i) => i);
    for (var i = 1; i <= a.length; i++) {
      final cur = List<int>.filled(b.length + 1, i);
      for (var j = 1; j <= b.length; j++) {
        cur[j] = math.min(math.min(prev[j] + 1, cur[j - 1] + 1), prev[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1));
      }
      prev = cur;
    }
    return prev[b.length];
  }

  /// The read most reads agree on, spaces ignored when comparing (the one
  /// written with spaces is returned); else the first.
  @visibleForTesting
  static String pickAgreed(List<String> reads) {
    if (reads.isEmpty) return '';
    String key(String s) => s.replaceAll(' ', '');
    var best = reads.first, bestN = 0;
    for (final r in reads) {
      final n = reads.where((x) => key(x) == key(r)).length;
      if (n > bestN || (n == bestN && key(r) == key(best) && r.length > best.length)) {
        best = r;
        bestN = n;
      }
    }
    return best;
  }

  /// The best letter at each step, repeats and blanks dropped.
  /// [chars]: the reader's letters in order (class 0 is "nothing").
  @visibleForTesting
  static String decode(List<dynamic> flat, int classes, String chars) {
    if (classes <= 1 || flat.isEmpty) return '';
    final letters = chars.runes.toList();
    final steps = flat.length ~/ classes;
    final out = StringBuffer();
    var last = 0;
    for (var t = 0; t < steps; t++) {
      var best = 0;
      var bestV = double.negativeInfinity;
      final base = t * classes;
      for (var c = 0; c < classes; c++) {
        final v = (flat[base + c] as num).toDouble();
        if (v > bestV) {
          bestV = v;
          best = c;
        }
      }
      if (best != 0 && best != last && best - 1 < letters.length) out.writeCharCode(letters[best - 1]);
      last = best;
    }
    return out.toString();
  }

  /// [line] as the reader wants it: grey, mirrored (the reader was taught on
  /// mirrored lines), 32 high, padded to 400 wide with its last column.
  static Float32List tensorOf(img.Image line) {
    var g = img.grayscale(img.Image.from(line));
    g = img.flipHorizontal(g);
    final w = math.max(1, math.min(lineWidth, (lineHeight * g.width / g.height).ceil()));
    // Shrinking: average the pixels (a plain cubic pick loses thin strokes).
    final shrink = g.height > lineHeight * 1.3;
    g = img.copyResize(g,
        width: w, height: lineHeight, interpolation: shrink ? img.Interpolation.average : img.Interpolation.cubic);
    final t = Float32List(lineHeight * lineWidth);
    for (var y = 0; y < lineHeight; y++) {
      var v = 0.0;
      for (var x = 0; x < lineWidth; x++) {
        if (x < w) v = (g.getPixel(x, y).r / 255 - 0.5) / 0.5;
        t[y * lineWidth + x] = v;
      }
    }
    return t;
  }

  /// [region] cut down to the writing in it: the dark strokes, without the
  /// empty paper around them and without a thin rule along the top or bottom
  /// (cards print a dotted line under each name). Null = no writing found.
  static img.Image? tighten(img.Image region) {
    final w = region.width, h = region.height;
    if (w < 8 || h < 8) return null;
    final g = img.grayscale(img.Image.from(region));
    final lum = Uint8List(w * h);
    var sum = 0.0, sum2 = 0.0;
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        final v = g.getPixel(x, y).r.toInt();
        lum[y * w + x] = v;
        sum += v;
        sum2 += v * v;
      }
    }
    final n = w * h;
    final mean = sum / n;
    final sd = math.sqrt(math.max(0, sum2 / n - mean * mean));
    // Ink = clearly darker than the paper (its faint pattern is not).
    final cut = math.min(mean - 1.6 * sd, mean - 28);
    bool ink(int x, int y) => lum[y * w + x] < cut;

    // A printed rule (cards: a dotted line under each name): a row whose ink
    // is spread along the width. Writing never fills a row from end to end:
    // the row must have ink in most of 12 equal stretches.
    final rule = List<bool>.filled(h, false);
    for (var y = 0; y < h; y++) {
      var parts = 0;
      for (var p = 0; p < 12; p++) {
        final x0 = p * w ~/ 12, x1 = (p + 1) * w ~/ 12;
        for (var x = x0; x < x1; x++) {
          if (ink(x, y)) {
            parts++;
            break;
          }
        }
      }
      if (parts >= 9) {
        for (var d = -2; d <= 2; d++) {
          if (y + d >= 0 && y + d < h) rule[y + d] = true;
        }
      }
    }
    final cols = Int32List(w);
    for (var y = 0; y < h; y++) {
      if (rule[y]) continue;
      for (var x = 0; x < w; x++) {
        if (ink(x, y)) cols[x]++;
      }
    }
    // The widest run of columns with ink; gaps up to a letter's height are
    // spaces between words, larger gaps end the writing.
    final gap = math.max(6, (h * 0.55).round());
    var bestA = -1, bestB = -1, bestInk = 0;
    var a = -1, b = -1, runInk = 0;
    void close() {
      if (a >= 0 && runInk > bestInk) {
        bestInk = runInk;
        bestA = a;
        bestB = b;
      }
      a = -1;
      runInk = 0;
    }

    for (var x = 0; x < w; x++) {
      if (cols[x] >= 2) {
        if (a >= 0 && x - b > gap) close();
        if (a < 0) a = x;
        b = x;
        runInk += cols[x];
      }
    }
    close();
    if (bestA < 0 || bestInk < h * 0.6) return null;
    var top = h, bottom = -1;
    for (var y = 0; y < h; y++) {
      if (rule[y]) continue;
      var c = 0;
      for (var x = bestA; x <= bestB; x++) {
        if (ink(x, y)) c++;
      }
      if (c >= 2) {
        top = math.min(top, y);
        bottom = math.max(bottom, y);
      }
    }
    if (bottom < top) return null;
    final pad = math.max(4, ((bottom - top) * 0.22).round());
    final x0 = math.max(0, bestA - pad), x1 = math.min(w - 1, bestB + pad);
    final y0 = math.max(0, top - pad), y1 = math.min(h - 1, bottom + pad);
    if (x1 - x0 < 12 || y1 - y0 < 8) return null;
    return img.copyCrop(region, x: x0, y: y0, width: x1 - x0 + 1, height: y1 - y0 + 1);
  }

  /// A read line as a person's name: Urdu letters and single spaces only,
  /// «محمد» parted from the word it ran into. '' when it is not a name
  /// (too short, too many words).
  static String cleanName(String raw) {
    var s = raw
        .replaceAll(RegExp('[^\u0621-\u063A\u0641-\u064A\u0671-\u06D3\u06D5\u06FA-\u06FC ]'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    s = s.replaceAllMapped(RegExp('(^| )محمد(?=[^ ])'), (m) => '${m.group(1)}محمد ');
    final words = s.split(' ').where((w) => w.isNotEmpty).toList();
    if (words.isEmpty || words.length > 5) return '';
    if (s.replaceAll(' ', '').runes.length < 3) return '';
    return words.join(' ');
  }
}
