// lib/services/card_photo_reader.dart
//
// Reads the text on a PHOTO of an identity card with the text reader built
// into Windows (Windows.Media.Ocr), through PowerShell — no extra package and
// nothing sent over the internet (user, 2026-12-03: "Windows reader for now").
// Phones use Google ML Kit (on the phone, offline).
//
// 2026-12-10 (user: "live camera not working, taken picture not working …
// it is taking a lot more time … only focus on text retrieval"):
// - ONE PowerShell reader is started once and kept running (`_WinOcrWorker`);
//   before, every still started a new PowerShell (1–2 s each) and read the
//   picture up to five times (upright / turned / mirrored). The Windows
//   reader itself needs ~0.1–0.3 s for a card.
// - Live camera stills are read upright only; turned / mirrored passes are
//   for chosen photos only.
// - No black-and-white copies, no Tesseract in live mode, no card picture.
// - Every line comes with its place in the picture (`CardTextRead`), so the
//   camera can show what was read where (`marksFor`).
//
// Limits (measured 2026-12-10 on a real card scan): the English text, CNIC
// and dates are read correctly. Urdu is NOT read: Windows has no Urdu reader,
// and Tesseract's Urdu model gives junk for the Nastaliq script printed on
// cards (even on a clean cut of just the name). The camera marks where the
// Urdu name is so it can be typed.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:ui' show Rect, ImmutableBuffer, ImageDescriptor;

import 'package:flutter/foundation.dart';
import 'package:flutter_zxing/flutter_zxing.dart' show zx, DecodeParams, Format;
import 'package:image/image.dart' as img;
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart'
    show TextRecognizer, TextRecognitionScript, InputImage;

import '../utils/cnic_parser_util.dart';
import '../utils/quiet_log.dart';
import 'urdu_line_reader.dart';

class CardPhotoReadResult {
  const CardPhotoReadResult({required this.text, this.error = ''});
  final String text;

  /// Plain-language reason when nothing could be read.
  final String error;
  bool get ok => error.isEmpty && text.trim().isNotEmpty;
}

/// One line of read text and where it is in the picture (null = unknown).
class CardTextLine {
  const CardTextLine(this.text, {this.rect, this.words = const []});
  final String text;
  final Rect? rect;

  /// Boxes of the words of [text] (split on spaces), when known.
  final List<({String text, Rect rect})> words;
}

/// What the reader found on one picture.
class CardTextRead {
  const CardTextRead({this.lines = const [], this.width = 0, this.height = 0, this.upright = true, this.error = ''});
  final List<CardTextLine> lines;

  /// Size of the picture the boxes belong to.
  final int width, height;

  /// False when the text was found only after turning / mirroring the
  /// picture: the boxes then do not match the picture as it is.
  final bool upright;
  final String error;

  String get text => lines.map((l) => l.text).where((t) => t.trim().isNotEmpty).join('\n');
  CardPhotoReadResult get res {
    if (error.isNotEmpty) return CardPhotoReadResult(text: '', error: error);
    final t = text;
    if (t.trim().isEmpty) return const CardPhotoReadResult(text: '', error: CardPhotoReader.noTextMessage);
    return CardPhotoReadResult(text: t);
  }

  bool get hasBoxes => upright && width > 0 && height > 0 && lines.any((l) => l.rect != null);
}

/// A field found on the picture, for drawing a box around it.
enum CardMarkKind { cnic, name, father, dob, phone, urdu }

class CardMark {
  const CardMark(this.kind, this.label, this.rect);
  final CardMarkKind kind;
  final String label;
  final Rect rect;
}

class CardPhotoReader {
  CardPhotoReader._();

  /// Photo reading needs Windows (the desktop app).
  static bool get isAvailable => !kIsWeb && Platform.isWindows;

  /// Barcode / QR reading (flutter_zxing) also works on phones.
  static bool get canReadCode => !kIsWeb && (Platform.isWindows || Platform.isAndroid || Platform.isIOS);

  /// A phone / tablet.
  static bool get isPhone => !kIsWeb && (Platform.isAndroid || Platform.isIOS);

  /// Picture types Windows can open for reading.
  static const imageExtensions = ['jpg', 'jpeg', 'png', 'bmp', 'gif', 'tif', 'tiff', 'heic', 'webp'];

  static const noTextMessage =
      'No text found on the photo. Take it again: card flat, filling the photo, good light, no glare.';

  static const _passMarker = '===GMWF-PASS===';
  static const _endMarker = '===GMWF-END===';

  /// PowerShell: loads the Windows reader and defines `Read-Card path
  /// allPasses`, which prints one block per pass: a marker line
  /// `===GMWF-PASS===|<turned 0/1>|<width>|<height>`, then one line per text
  /// line: `B|x,y,w,h;x,y,w,h…|<text>` (a box per word, in the picture's own
  /// pixels). Errors print one line starting with "ERROR:".
  static String _scriptBody() => '''
\$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
Add-Type -AssemblyName System.Runtime.WindowsRuntime
\$asTask = ([System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
  \$_.Name -eq 'AsTask' -and \$_.GetParameters().Count -eq 1 -and \$_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1'
})[0]
function Wait-Op(\$op, [Type]\$t) {
  \$task = \$asTask.MakeGenericMethod(\$t).Invoke(\$null, @(\$op))
  [void]\$task.Wait(-1)
  \$task.Result
}
function Out-Line(\$s) { [Console]::Out.WriteLine(\$s) }
[void][Windows.Storage.StorageFile, Windows.Storage, ContentType = WindowsRuntime]
[void][Windows.Media.Ocr.OcrEngine, Windows.Foundation, ContentType = WindowsRuntime]
[void][Windows.Graphics.Imaging.BitmapDecoder, Windows.Graphics, ContentType = WindowsRuntime]
[void][Windows.Globalization.Language, Windows.Globalization, ContentType = WindowsRuntime]
\$engine = [Windows.Media.Ocr.OcrEngine]::TryCreateFromLanguage([Windows.Globalization.Language]::new('en-US'))
if (\$null -eq \$engine) { \$engine = [Windows.Media.Ocr.OcrEngine]::TryCreateFromUserProfileLanguages() }
\$cnicRx = '\\d{5}\\s*[-‐–]?\\s*\\d{7}\\s*[-‐–]?\\s*\\d'

function Read-Card([string]\$p, [bool]\$all) {
  if (\$null -eq \$engine) { Out-Line 'ERROR:NOENGINE'; return }
  \$file = Wait-Op ([Windows.Storage.StorageFile]::GetFileFromPathAsync(\$p)) ([Windows.Storage.StorageFile])
  \$stream = Wait-Op (\$file.OpenAsync([Windows.Storage.FileAccessMode]::Read)) ([Windows.Storage.Streams.IRandomAccessStream])
  try {
    \$decoder = Wait-Op ([Windows.Graphics.Imaging.BitmapDecoder]::CreateAsync(\$stream)) ([Windows.Graphics.Imaging.BitmapDecoder])
    # Webcam stills: card letters are small, so small pictures are read 2x.
    \$max = [Windows.Media.Ocr.OcrEngine]::MaxImageDimension
    \$long = [double][Math]::Max(\$decoder.OrientedPixelWidth, \$decoder.OrientedPixelHeight)
    \$target = if (\$long -lt 2400) { \$long * 2 } else { \$long }
    \$scale = [Math]::Min(\$target, [double]\$max) / \$long
    \$R = [Windows.Graphics.Imaging.BitmapRotation]
    # (Assigned inside each branch: an if-expression would flatten a list
    # of one pass into its two values.)
    if (\$all) {
      \$passes = @(@(\$false, \$R::None), @(\$false, \$R::Clockwise270Degrees), @(\$false, \$R::Clockwise90Degrees),
        @(\$false, \$R::Clockwise180Degrees), @(\$true, \$R::None))
    } else { \$passes = @(,@(\$false, \$R::None)) }
    foreach (\$ps in \$passes) {
      \$tf = New-Object Windows.Graphics.Imaging.BitmapTransform
      if ([Math]::Abs(\$scale - 1.0) -gt 0.01) {
        \$tf.ScaledWidth = [uint32][Math]::Floor(\$decoder.PixelWidth * \$scale)
        \$tf.ScaledHeight = [uint32][Math]::Floor(\$decoder.PixelHeight * \$scale)
        \$tf.InterpolationMode = [Windows.Graphics.Imaging.BitmapInterpolationMode]::Fant
      }
      if (\$ps[0]) { \$tf.Flip = [Windows.Graphics.Imaging.BitmapFlip]::Horizontal }
      \$tf.Rotation = \$ps[1]
      \$bmp = Wait-Op (\$decoder.GetSoftwareBitmapAsync(
          [Windows.Graphics.Imaging.BitmapPixelFormat]::Bgra8,
          [Windows.Graphics.Imaging.BitmapAlphaMode]::Premultiplied,
          \$tf,
          [Windows.Graphics.Imaging.ExifOrientationMode]::RespectExifOrientation,
          [Windows.Graphics.Imaging.ColorManagementMode]::DoNotColorManage)) ([Windows.Graphics.Imaging.SoftwareBitmap])
      \$res = Wait-Op (\$engine.RecognizeAsync(\$bmp)) ([Windows.Media.Ocr.OcrResult])
      \$turned = if (\$ps[0] -or \$ps[1] -ne \$R::None) { 1 } else { 0 }
      Out-Line ('$_passMarker|' + \$turned + '|' + \$decoder.OrientedPixelWidth + '|' + \$decoder.OrientedPixelHeight)
      \$all2 = ''
      foreach (\$l in \$res.Lines) {
        \$boxes = @(\$l.Words | ForEach-Object {
          \$r = \$_.BoundingRect
          '{0},{1},{2},{3}' -f [int](\$r.X / \$scale), [int](\$r.Y / \$scale), [int](\$r.Width / \$scale), [int](\$r.Height / \$scale)
        }) -join ';'
        Out-Line ('B|' + \$boxes + '|' + \$l.Text)
        \$all2 += ' ' + \$l.Text
      }
      if (\$all2 -match \$cnicRx) { break }
    }
  } finally { \$stream.Dispose() }
}
''';

  /// One-shot script for [imagePath] (fallback when the kept reader fails).
  @visibleForTesting
  static String buildScript(String imagePath, {bool allPasses = true}) {
    final p = imagePath.replaceAll("'", "''");
    return '''
try {
${_scriptBody()}
  Read-Card '$p' \$${allPasses ? 'true' : 'false'}
} catch {
  [Console]::Out.WriteLine('ERROR:' + \$_.Exception.Message)
}
''';
  }

  /// What the kept reader loads once: the reader and `Read-Card`.
  /// PowerShell takes its commands from its input (`-Command -`): it
  /// swallows any other input after the first line (2026-12-10, tested), so
  /// the script is loaded with one command line and each picture is one
  /// more command line (`_requestLine`).
  @visibleForTesting
  static String workerScript() => _workerScript();
  static String _workerScript() => '''
try {
${_scriptBody()}
} catch {
  [Console]::Out.WriteLine('ERROR:' + \$_.Exception.Message)
}
''';

  static String _fromB64(String s) =>
      "([System.Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('${base64.encode(utf8.encode(s))}')))";

  /// The one line that loads [_workerScript] into the kept PowerShell.
  static String _loadLine() => ". ([ScriptBlock]::Create(${_fromB64(_workerScript())}))";

  /// One picture: read it, then always the end marker.
  static String _requestLine(String path, bool allPasses) =>
      "try { Read-Card ${_fromB64(path)} \$${allPasses ? 'true' : 'false'} } "
      "catch { [Console]::Out.WriteLine('ERROR:' + \$_.Exception.Message) }; "
      "[Console]::Out.WriteLine('$_endMarker'); [Console]::Out.Flush()";

  /// Starts the kept Windows reader early (camera opening), so the first
  /// still does not wait for PowerShell to start.
  static void warmUp() {
    if (isAvailable) unawaited(_WinOcrWorker.ensure().then((_) {}, onError: (_) {}));
  }

  /// Reads the text on [imagePath], with the place of every line.
  /// [allPasses]: also try the picture turned / mirrored (chosen photos).
  static Future<CardTextRead> readLines(String imagePath, {bool allPasses = false}) async {
    if (isPhone) return _readLinesPhone(imagePath);
    if (!isAvailable) return const CardTextRead(error: 'Reading a card photo works in the Windows app only.');
    // Windows opens the file by its full path with backslashes only.
    imagePath = File(imagePath).absolute.path.replaceAll('/', '\\');
    if (!File(imagePath).existsSync()) return const CardTextRead(error: 'The photo file was not found.');
    try {
      final out = await _WinOcrWorker.read(imagePath, allPasses);
      return parseRead(out.join('\n'));
    } catch (e, st) {
      logQuiet(e, st, 'card_photo_reader#worker');
    }
    // The kept reader failed: one separate run.
    try {
      final res = await Process.run(
        'powershell',
        ['-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-Command', buildScript(imagePath, allPasses: allPasses)],
        stdoutEncoding: utf8,
        stderrEncoding: utf8,
      ).timeout(const Duration(seconds: 40));
      return parseRead(res.stdout.toString());
    } catch (e) {
      return CardTextRead(error: 'Windows could not read the photo ($e).');
    }
  }

  /// Reads the text on the photo at [imagePath] (English only).
  static Future<CardPhotoReadResult> readText(String imagePath, {bool allPasses = true}) async =>
      (await readLines(imagePath, allPasses: allPasses)).res;

  /// Phones: Google ML Kit text reader (on the phone, nothing sent online;
  /// English / Latin letters only).
  static TextRecognizer? _phoneReader;
  static Future<CardTextRead> _readLinesPhone(String imagePath) async {
    if (!File(imagePath).existsSync()) return const CardTextRead(error: 'The photo file was not found.');
    try {
      _phoneReader ??= TextRecognizer(script: TextRecognitionScript.latin);
      final r = await _phoneReader!.processImage(InputImage.fromFilePath(imagePath));
      final lines = <CardTextLine>[
        for (final b in r.blocks)
          for (final l in b.lines)
            if (l.text.trim().isNotEmpty)
              CardTextLine(l.text,
                  rect: l.boundingBox, words: [for (final e in l.elements) (text: e.text, rect: e.boundingBox)]),
      ];
      var w = 0, h = 0;
      try {
        final buf = await ImmutableBuffer.fromFilePath(imagePath);
        final d = await ImageDescriptor.encoded(buf);
        w = d.width;
        h = d.height;
        d.dispose();
        buf.dispose();
        // The reader turns the photo upright; the file may be stored sideways.
        final right = lines.fold<double>(0, (m, l) => math.max(m, l.rect?.right ?? 0));
        if (right > w * 1.05 && right <= h * 1.05) (w, h) = (h, w);
      } catch (e, st) {
        logQuiet(e, st, 'card_photo_reader#phone_size');
      }
      return CardTextRead(lines: lines, width: w, height: h);
    } catch (e) {
      return CardTextRead(error: 'The phone could not read the photo ($e).');
    }
  }

  /// Turns the script's output into a read: the pass with the most card
  /// details wins, the first one on a tie.
  @visibleForTesting
  static CardTextRead parseRead(String out) {
    final raw = const LineSplitter().convert(out).map((l) => l.trimRight()).toList();
    final err = raw.where((l) => l.startsWith('ERROR:')).firstOrNull;
    final passes = <({List<CardTextLine> lines, bool turned, int w, int h})>[];
    var cur = (lines: <CardTextLine>[], turned: false, w: 0, h: 0);
    passes.add(cur);
    for (final l in raw) {
      if (l.startsWith('ERROR:') || l == _endMarker) continue;
      if (l.startsWith(_passMarker) || l == '===GMWF-FLIPPED===') {
        final f = l.split('|');
        cur = (
          lines: <CardTextLine>[],
          turned: f.length > 1 && f[1] == '1',
          w: f.length > 2 ? int.tryParse(f[2]) ?? 0 : 0,
          h: f.length > 3 ? int.tryParse(f[3]) ?? 0 : 0,
        );
        passes.add(cur);
        continue;
      }
      cur.lines.add(_parseLine(l));
    }
    if (err != null && passes.every((p) => p.lines.isEmpty)) {
      final why = err.substring(6).trim();
      if (why == 'NOENGINE') {
        return const CardTextRead(
            error: 'This PC has no Windows text reader. Add English in Windows Settings › Time & language › Language.');
      }
      return CardTextRead(error: 'Windows could not read the photo: $why');
    }
    ({List<CardTextLine> lines, bool turned, int w, int h})? best;
    var bestScore = -1;
    for (final p in passes) {
      final t = p.lines.map((l) => l.text).where((t) => t.trim().isNotEmpty).join('\n');
      if (t.isEmpty) continue;
      final s = _score(t);
      if (s > bestScore) {
        bestScore = s;
        best = p;
      }
    }
    if (best == null) return const CardTextRead(error: noTextMessage);
    return CardTextRead(
        lines: best.lines.where((l) => l.text.trim().isNotEmpty).toList(),
        width: best.w,
        height: best.h,
        upright: !best.turned);
  }

  static CardTextLine _parseLine(String l) {
    if (!l.startsWith('B|')) return CardTextLine(l);
    final cut = l.indexOf('|', 2);
    if (cut < 0) return CardTextLine(l.substring(2));
    final text = l.substring(cut + 1);
    final boxes = <Rect>[];
    for (final b in l.substring(2, cut).split(';')) {
      final n = b.split(',').map(int.tryParse).toList();
      if (n.length == 4 && !n.contains(null)) {
        boxes.add(Rect.fromLTWH(n[0]!.toDouble(), n[1]!.toDouble(), n[2]!.toDouble(), n[3]!.toDouble()));
      }
    }
    if (boxes.isEmpty) return CardTextLine(text);
    final words = text.split(' ').where((w) => w.isNotEmpty).toList();
    final rect = boxes.reduce((a, b) => a.expandToInclude(b));
    return CardTextLine(text,
        rect: rect,
        words: words.length == boxes.length
            ? [for (var i = 0; i < words.length; i++) (text: words[i], rect: boxes[i])]
            : const []);
  }

  /// Old name kept for tests / callers: the text of [parseRead].
  @visibleForTesting
  static CardPhotoReadResult parseOutput(String out) => parseRead(out).res;

  /// Reads the barcode / QR code on a card picture (back of the card):
  /// QR (smart cards) and PDF417 (older cards), also when mirrored.
  /// [codeFound] is true when a code was decoded at all; [read] holds the
  /// CNIC when the code carries a readable one (some codes are encrypted).
  static Future<({bool codeFound, CnicParsedResult read})> readCode(String imagePath) async {
    const none = (codeFound: false, read: CnicParsedResult(cnic: '', name: ''));
    if (!canReadCode) return none;
    try {
      var code = await Isolate.run(() => _readCodeInBackground(imagePath));
      if (!code.valid) {
        // A small code in a phone photo (2026-12-22): cut to the card and
        // enlarge, then try once more.
        final copy = await Isolate.run(() => cleanCopySync(imagePath, colour: true, long: 2400));
        if (copy != null) {
          try {
            code = await Isolate.run(() => _readCodeInBackground(copy));
          } finally {
            try {
              File(copy).deleteSync();
            } catch (_) {}
          }
        }
      }
      if (!code.valid) return none;
      var parsed = CnicParserUtil.parsePdf417Barcode(code.text ?? '');
      if (!parsed.isSuccess && code.raw != null) {
        parsed = CnicParserUtil.parsePdf417Barcode(latin1.decode(code.raw!, allowInvalid: true));
      }
      return (codeFound: true, read: parsed);
    } catch (_) {
      return none;
    }
  }

  static Future<({bool valid, String? text, Uint8List? raw})> _readCodeInBackground(String imagePath) async {
    final code = await zx.readBarcodeImagePathString(
      imagePath,
      DecodeParams(format: Format.any, tryHarder: true, tryRotate: true, tryInverted: true, maxSize: 2600),
    );
    return (valid: code.isValid, text: code.text, raw: code.rawBytes);
  }

  /// Card shape (85.6 × 54 mm) and how much of the camera picture's width
  /// the frame drawn over the live picture takes.
  static const cardAspect = 85.6 / 54;
  static const guideWidthFactor = 0.78;

  /// Turns a still upright, cuts it to the card frame (when [boxAspect]) and
  /// mirrors it (when [mirror]), in a background isolate. Only used when a
  /// cut / mirror is really needed (phones with "Flip"); the Windows reader
  /// enlarges small pictures itself.
  static Future<String?> prepareStill(String path, {double? boxAspect, bool mirror = false}) async {
    if (kIsWeb) return null;
    try {
      return await Isolate.run(() => prepareStillSync(path, boxAspect: boxAspect, mirror: mirror));
    } catch (_) {
      return null;
    }
  }

  @visibleForTesting
  static String? prepareStillSync(String path, {double? boxAspect, bool mirror = false}) {
    var pic = img.decodeImage(File(path).readAsBytesSync());
    if (pic == null) return null;
    pic = img.bakeOrientation(pic);
    if (boxAspect != null && boxAspect > 0) {
      final r = cardCropRect(pic.width, pic.height, boxAspect);
      pic = img.copyCrop(pic, x: r.x, y: r.y, width: r.w, height: r.h);
    }
    if (mirror) pic = img.flipHorizontal(pic);
    final out = '${path}_read.jpg';
    File(out).writeAsBytesSync(img.encodeJpg(pic, quality: 92));
    return out;
  }

  /// The part of a still of [w] × [h] that shows the card frame.
  @visibleForTesting
  static ({int x, int y, int w, int h}) cardCropRect(int w, int h, double boxAspect) {
    double visW = w.toDouble(), visH = h.toDouble();
    if (w / h > boxAspect) {
      visW = h * boxAspect;
    } else {
      visH = w / boxAspect;
    }
    final guideW = visW * guideWidthFactor;
    final guideH = guideW / cardAspect;
    final cw = math.min(visW, guideW * 1.25).round();
    final ch = math.min(visH, guideH * 1.6).round();
    return (x: ((w - cw) / 2).round(), y: ((h - ch) / 2).round(), w: cw, h: ch);
  }

  // ── Sharpness: only to explain a read that found nothing ──

  /// Below this a picture counts as blurry (variance of the edge filter on a
  /// grey, contrast-stretched copy 800 px wide).
  static const blurryBelow = 250.0;

  @visibleForTesting
  static double sharpnessOf(img.Image pic) {
    var g = img.grayscale(img.copyResize(pic, width: 800, interpolation: img.Interpolation.average));
    g = img.normalize(g, min: 0, max: 255);
    final w = g.width, h = g.height;
    final lum = Float64List(w * h);
    for (final p in g) {
      lum[p.y * w + p.x] = p.r.toDouble();
    }
    var sum = 0.0, sum2 = 0.0;
    var n = 0;
    for (var y = 1; y < h - 1; y++) {
      for (var x = 1; x < w - 1; x++) {
        final i = y * w + x;
        final v = 4 * lum[i] - lum[i - 1] - lum[i + 1] - lum[i - w] - lum[i + w];
        sum += v;
        sum2 += v * v;
        n++;
      }
    }
    if (n == 0) return 0;
    final mean = sum / n;
    return sum2 / n - mean * mean;
  }

  /// Black-and-white copy (local-average threshold), used for poor photos.
  static img.Image blackAndWhite(img.Image pic) {
    final g = img.normalize(img.grayscale(img.Image.from(pic)), min: 0, max: 255);
    final w = g.width, h = g.height;
    final integral = Float64List((w + 1) * (h + 1));
    for (var y = 0; y < h; y++) {
      var row = 0.0;
      for (var x = 0; x < w; x++) {
        row += g.getPixel(x, y).r;
        integral[(y + 1) * (w + 1) + x + 1] = integral[y * (w + 1) + x + 1] + row;
      }
    }
    final r = math.max(8, math.max(w, h) ~/ 50);
    final out = img.Image(width: w, height: h);
    for (var y = 0; y < h; y++) {
      final y0 = math.max(0, y - r), y1 = math.min(h, y + r + 1);
      for (var x = 0; x < w; x++) {
        final x0 = math.max(0, x - r), x1 = math.min(w, x + r + 1);
        final s = integral[y1 * (w + 1) + x1] - integral[y0 * (w + 1) + x1] - integral[y1 * (w + 1) + x0] + integral[y0 * (w + 1) + x0];
        final mean = s / ((x1 - x0) * (y1 - y0));
        final v = g.getPixel(x, y).r < mean - 8 ? 0 : 255;
        out.setPixelRgb(x, y, v, v, v);
      }
    }
    return out;
  }

  static Future<double?> _sharpnessOfFile(String path) async {
    try {
      return await Isolate.run(() {
        final pic = img.decodeImage(File(path).readAsBytesSync());
        return pic == null ? null : sharpnessOf(pic);
      });
    } catch (_) {
      return null;
    }
  }

  /// Reads the FRONT of a card from a photo. [quick] (live camera): the
  /// picture is read upright only, nothing else. Otherwise (a chosen photo or
  /// "Take photo"): turned / mirrored passes, then Tesseract (English) when
  /// Windows found nothing. [mirror] (phones with "Flip"): read mirrored.
  /// When nothing is found the sharpness is measured to explain why.
  static Future<({CardPhotoReadResult res, bool blurry, double? sharpness, String? preparedPath, CardTextRead read})>
      readCardFront(
    String path, {
    double? boxAspect,
    bool mirror = false,
    bool quick = false,
  }) async {
    String? prepared;
    if (mirror || boxAspect != null) prepared = await prepareStill(path, boxAspect: boxAspect, mirror: mirror);
    final p = prepared ?? path;
    var read = await readLines(p, allPasses: !quick);
    read = await _withUrdu(p, read);
    // Not everything found (2026-12-22: small card in a phone photo, the
    // father's name and the rest were lost): read cleaned copies too.
    // Also when everything English was found but the picture had to be
    // turned for it (then there are no places to find the Urdu name by).
    if (!quick && (_score(read.text) < 5 || (UrduLineReader.isAvailable && !_hasUrduName(read.text)))) {
      // Photocopies / soft photos (user's example 2026-12-10: a copy lying
      // sideways on a desk): cut to the paper, enlarge, black and white, and
      // read that copy turned each way, with Windows and with Tesseract.
      final better = await _readCleanCopies(p);
      if (better != null) {
        final joined = joinReads([read.text, better.text]);
        if (_score(joined) > _score(read.text) || (_hasUrduName(joined) && !_hasUrduName(read.text))) {
          read = CardTextRead(
              lines: [for (final l in const LineSplitter().convert(joined)) CardTextLine(l)], upright: false);
        }
      }
    }
    var res = read.res;
    double? sharp;
    var blurry = false;
    if (!res.ok && (res.error.isEmpty || res.error == noTextMessage)) {
      sharp = await _sharpnessOfFile(p);
      blurry = sharp != null && sharp < blurryBelow;
      if (blurry) res = const CardPhotoReadResult(text: '', error: blurryMessage);
    }
    return (res: res, blurry: blurry, sharpness: sharp, preparedPath: prepared, read: read);
  }

  static bool _hasUrduName(String text) {
    if (text.isEmpty) return false;
    final r = CnicParserUtil.parseCardFrontText(text);
    return r.nameUrdu.isNotEmpty || CnicParserUtil.hasUrdu(r.name);
  }

  static bool _hasCnic(String text) => text.isNotEmpty && CnicParserUtil.parseCardFrontText(text).cnic.isNotEmpty;

  /// Reads cleaned copies of [path] (see [cleanCopySync]) turned 0 / 270 /
  /// 90 (a portrait picture tries the turned ones first). For each turn:
  ///   1. the colour copy (cut to the card, enlarged) with this device's own
  ///      reader (Windows, or ML Kit on a phone): fast, and the best read of
  ///      a real card photographed small;
  ///   2. only when that gave no CNIC: the black-and-white copy with the
  ///      Windows reader and Tesseract (photocopies), then a larger one.
  /// Stops at the first turn that gives the CNIC. Returns the joined read
  /// (boxes dropped: they belong to the copies, not the photo), or null.
  static Future<CardTextRead?> _readCleanCopies(String path) async {
    if (kIsWeb) return null;
    final texts = <String>[];
    final made = <String>[];
    int total() => _score(joinReads(texts));
    Future<void> add(String? copy, {bool own = true, bool tess = false}) async {
      if (copy == null) return;
      made.add(copy);
      if (own && (isAvailable || isPhone)) {
        final t = (await _withUrdu(copy, await readLines(copy))).text;
        if (_score(t) > 0) texts.add(t);
      }
      if (tess && TesseractReader.isInstalled) {
        final plain = await TesseractReader.read(copy);
        var t = plain.ok ? plain.text : '';
        // The card's number found on this copy and no Urdu name yet: read
        // the copy once more for the place of each line, and the Urdu names
        // from there (a photocopy the Windows reader cannot read at all).
        if (_hasCnic(t) && !_hasUrduName(joinReads([...texts, t]))) {
          final placed = await _withUrdu(copy, await TesseractReader.readLines(copy),
              known: CnicParserUtil.parseCardFrontText(joinReads([...texts, t])));
          final urdu = placed.lines.map((l) => l.text).where((l) =>
              l.startsWith(CnicParserUtil.urduNameLabel) || l.startsWith(CnicParserUtil.urduFatherLabel));
          if (urdu.isNotEmpty) t = [t, ...urdu].join('\n');
        }
        if (_score(t) > 0) texts.add(t);
      }
    }

    try {
      final portrait = await Isolate.run(() {
        final pic = img.decodeImage(File(path).readAsBytesSync());
        return pic != null && img.bakeOrientation(pic).height > pic.width * 1.1;
      });
      for (final turn in portrait ? const [270, 90, 0] : const [0, 270, 90]) {
        await add(await Isolate.run(() => cleanCopySync(path, turn: turn, colour: true, long: 2000)));
        if (total() >= 5) break;
        if (!_hasCnic(joinReads(texts))) {
          await add(await Isolate.run(() => cleanCopySync(path, turn: turn)), tess: true);
          if (_hasCnic(joinReads(texts)) && total() < 5 && TesseractReader.isInstalled) {
            await add(await Isolate.run(() => cleanCopySync(path, turn: turn, long: 3000)), own: false, tess: true);
          }
        }
        if (_hasCnic(joinReads(texts))) break; // this is the way up: no other turn
      }
    } catch (e, st) {
      // Keep what the normal read gave.
      logQuiet(e, st, 'card_photo_reader#clean_copies');
    } finally {
      for (final m in made) {
        try {
          File(m).deleteSync();
        } catch (_) {}
      }
    }
    if (texts.isEmpty) return null;
    final joined = joinReads(texts);
    return CardTextRead(lines: [for (final l in const LineSplitter().convert(joined)) CardTextLine(l)], upright: false);
  }

  /// Several reads of one card joined into one text: the details each read
  /// found (the read with most details first, the others fill what it
  /// lacks) as plain labelled lines, then the best read's own text (for a
  /// phone number written on the copy).
  static String joinReads(List<String> texts) {
    final sorted = [...texts]..sort((a, b) => _score(b).compareTo(_score(a)));
    CnicParsedResult? acc;
    for (final t in sorted) {
      final r = CnicParserUtil.parseCardFrontText(t);
      acc = acc == null ? r : mergeReads(acc, r);
    }
    if (acc == null) return '';
    // The name: the one most reads agree on; a line of many very short
    // "words" is noise from a poor copy ("EEE NER EE CE AN ENE").
    final parsedAll = [for (final t in sorted) CnicParserUtil.parseCardFrontText(t)];
    final name = bestName([for (final r in parsedAll) r.name]);
    final father = bestName([for (final r in parsedAll) r.fatherName]);
    acc = CnicParsedResult(
      cnic: acc.cnic,
      name: name,
      nameUrdu: acc.nameUrdu,
      fatherName: father,
      fatherNameUrdu: acc.fatherNameUrdu,
      dob: acc.dob,
      cnicDoubt: acc.cnicDoubt,
    );
    // Reads that disagree on the number: say so (a wrong digit cannot be
    // told from a right one, the person at the desk must compare).
    final mainCnic = acc.cnic;
    final cnics = <String>{
      for (final t in sorted) CnicParserUtil.parseCardFrontText(t).cnic,
      ...acc.cnicDoubt.split(', '),
    }..removeWhere((x) => x.isEmpty || x == mainCnic);
    return [
      if (cnics.isNotEmpty) '${CnicParserUtil.cnicDoubtLabel} ${cnics.join(', ')}',
      if (acc.name.isNotEmpty) ...['Name', acc.name],
      if (acc.nameUrdu.isNotEmpty) '${CnicParserUtil.urduNameLabel} ${acc.nameUrdu}',
      if (acc.fatherName.isNotEmpty && !CnicParserUtil.hasUrdu(acc.fatherName)) ...['Father Name', acc.fatherName],
      if (acc.fatherNameUrdu.isNotEmpty)
        '${CnicParserUtil.urduFatherLabel} ${acc.fatherNameUrdu}'
      else if (CnicParserUtil.hasUrdu(acc.fatherName))
        '${CnicParserUtil.urduFatherLabel} ${acc.fatherName}',
      if (acc.cnic.isNotEmpty) ...['Identity Number', acc.cnic],
      if (acc.dob.isNotEmpty) ...['Date of Birth', acc.dob],
      if (sorted.isNotEmpty) sorted.first,
    ].join('\n');
  }

  /// The most believable of several reads of one name: more reads agreeing
  /// wins; words of one or two letters and long runs of words count against.
  /// The first read wins a tie. Empty when none.
  @visibleForTesting
  static String bestName(List<String> names) {
    final seen = <String, int>{};
    for (final n in names) {
      final k = n.trim();
      if (k.isNotEmpty) seen[k] = (seen[k] ?? 0) + 1;
    }
    var best = '';
    var bestScore = -1 << 30;
    for (final e in seen.entries) {
      final words = e.key.split(RegExp(r'\s+'));
      final short = words.where((w) => w.length <= 2).length;
      // Two to four proper words read like a name; one word with hardly a
      // vowel ("NARMSS") reads like noise from a poor copy.
      final proper = words.length >= 2 && words.length <= 4 && short == 0;
      final vowels = RegExp('[AEIOU]', caseSensitive: false).allMatches(e.key).length;
      final odd = vowels * 4 < e.key.replaceAll(' ', '').length;
      final score = e.value * 10 - short * 4 - (words.length > 4 ? (words.length - 4) * 3 : 0) + (proper ? 6 : 0) - (odd ? 6 : 0);
      if (score > bestScore) {
        bestScore = score;
        best = e.key;
      }
    }
    return best;
  }

  /// A copy made for reading a poor photo: turned by [turn] degrees, cut to
  /// the light paper when it lies on a darker background, enlarged so the
  /// card is about 1800 px wide, and black and white. Null if unreadable.
  @visibleForTesting
  static String? cleanCopySync(String path, {int turn = 0, bool colour = false, int long = 1800}) {
    final first = img.decodeImage(File(path).readAsBytesSync());
    if (first == null) return null;
    final pic = cleanCopyImage(img.bakeOrientation(first), turn: turn, colour: colour, long: long);
    final out = '${path}_clean$turn${colour ? 'c' : 'b'}$long.png';
    File(out).writeAsBytesSync(img.encodePng(pic));
    return out;
  }

  /// The cleaned copy of an upright picture, in memory (the web has no
  /// files): turned, cut to the paper, enlarged to [long], and black and
  /// white unless [colour].
  static img.Image cleanCopyImage(img.Image pic, {int turn = 0, bool colour = false, int long = 1800}) {
    if (turn % 360 != 0) pic = img.copyRotate(pic, angle: turn);
    final cut = paperRect(pic);
    if (cut != null) pic = img.copyCrop(pic, x: cut.x, y: cut.y, width: cut.w, height: cut.h);
    final side = math.max(pic.width, pic.height);
    if (side < long) {
      final k = long / side;
      pic = img.copyResize(pic,
          width: (pic.width * k).round(), height: (pic.height * k).round(), interpolation: img.Interpolation.cubic);
    }
    // Colour copy: only cut and enlarged. A plastic card in a phone photo
    // reads best this way (black and white loses the thin letters).
    return colour ? pic : blackAndWhite(pic);
  }

  /// Where the light paper is, when it lies on a darker background: rows and
  /// columns with at least a third of their pixels light. Null when there is
  /// no clear paper (the whole picture is light, or the part is too small).
  @visibleForTesting
  static ({int x, int y, int w, int h})? paperRect(img.Image pic) {
    final small = img.grayscale(img.copyResize(pic, width: math.min(pic.width, 600)));
    final w = small.width, h = small.height;
    final k = pic.width / w;
    // Light = clearly brighter than the picture's average.
    var sum = 0.0;
    for (final p in small) {
      sum += p.r;
    }
    final light = math.max(120.0, sum / (w * h) + 20);
    bool rowLight(int y) {
      var n = 0;
      for (var x = 0; x < w; x++) {
        if (small.getPixel(x, y).r > light) n++;
      }
      return n > w * 0.33;
    }

    bool colLight(int x, int t, int b) {
      var n = 0;
      for (var y = t; y <= b; y++) {
        if (small.getPixel(x, y).r > light) n++;
      }
      return n > (b - t + 1) * 0.33;
    }

    var t = 0, b = h - 1;
    while (t < h && !rowLight(t)) {
      t++;
    }
    while (b > t && !rowLight(b)) {
      b--;
    }
    if (b - t < h * 0.2) return null;
    var l = 0, r = w - 1;
    while (l < w && !colLight(l, t, b)) {
      l++;
    }
    while (r > l && !colLight(r, t, b)) {
      r--;
    }
    if (r - l < w * 0.2) return null;
    if (r - l > w * 0.95 && b - t > h * 0.95) return null; // nothing to cut
    final pad = 6;
    final x0 = math.max(0, ((l - pad) * k).floor()), y0 = math.max(0, ((t - pad) * k).floor());
    final x1 = math.min(pic.width, ((r + pad) * k).ceil()), y1 = math.min(pic.height, ((b + pad) * k).ceil());
    return (x: x0, y: y0, w: x1 - x0, h: y1 - y0);
  }

  static const blurryMessage =
      'The picture is too blurry to read. Hold the card closer so it fills the frame, keep it still for a moment, '
      'in good light without glare.';

  /// How many card details a read gives (CNIC counts double).
  static int _score(String text) {
    if (text.isEmpty) return 0;
    final r = CnicParserUtil.parseCardFrontText(text);
    return (r.cnic.isNotEmpty ? 2 : 0) +
        (r.name.isNotEmpty ? 1 : 0) +
        (r.fatherName.isNotEmpty ? 1 : 0) +
        (r.dob.isNotEmpty ? 1 : 0);
  }

  /// Joins reads of several frames of the same card (live camera): each field
  /// keeps the first value found.
  static CnicParsedResult mergeReads(CnicParsedResult a, CnicParsedResult b) {
    String pick(String x, String y) => x.isNotEmpty ? x : y;
    final cnic = pick(a.cnic, b.cnic);
    final phoneFromA = a.phone.isNotEmpty;
    return CnicParsedResult(
      cnic: cnic,
      name: pick(a.name, b.name),
      nameUrdu: pick(a.nameUrdu, b.nameUrdu),
      fatherName: pick(a.fatherName, b.fatherName),
      fatherNameUrdu: pick(a.fatherNameUrdu, b.fatherNameUrdu),
      dob: pick(a.dob, b.dob),
      rawText: [a.rawText, b.rawText].where((t) => t.isNotEmpty).join('\n---\n'),
      isSuccess: cnic.isNotEmpty,
      phone: phoneFromA ? a.phone : b.phone,
      phoneProblem: phoneFromA ? a.phoneProblem : b.phoneProblem,
      cnicDoubt: {
        ...a.cnicDoubt.split(', '),
        ...b.cnicDoubt.split(', '),
        if (a.cnic.isNotEmpty && b.cnic.isNotEmpty && a.cnic != b.cnic) b.cnic,
      }.where((x) => x.isNotEmpty && x != cnic).join(', '),
    );
  }

  /// A live read is complete when the CNIC and the name are both found.
  static bool isComplete(CnicParsedResult r) => r.cnic.isNotEmpty && r.name.isNotEmpty;

  // ── What was read where ──

  /// Where the Urdu name and the Urdu father's name are printed on the
  /// picture of [read]: under each English name, right-aligned, down to the
  /// next label, and never as far right as the photograph. Null = not found.
  static ({Rect? name, Rect? father}) urduRegions(CardTextRead read, CnicParsedResult parsed) {
    if (!read.hasBoxes) return (name: null, father: null);
    String letters(String s) => s.toUpperCase().replaceAll(RegExp(r'[^A-Z]'), '');
    final placed = [
      for (final l in read.lines)
        if (l.rect != null) l,
    ];
    // The line a name is printed on: the whole name, else (a poor copy read
    // in pieces) the line holding most of its words. [not]: a line already
    // taken (father and child often share a word).
    Rect? lineOf(String english, {Rect? not, double below = 0}) {
      final want = letters(english);
      if (want.isEmpty || CnicParserUtil.hasUrdu(english)) return null;
      bool ok(CardTextLine l) => l.rect != not && l.rect!.top >= below;
      for (final l in placed) {
        if (ok(l) && letters(l.text).contains(want)) return l.rect;
      }
      final words = english.toUpperCase().split(RegExp(r'[^A-Z]+')).where((w) => w.length >= 4).toList();
      Rect? best;
      var bestN = 0;
      for (final l in placed) {
        if (!ok(l)) continue;
        final t = letters(l.text);
        final n = words.where(t.contains).length;
        if (n > bestN) {
          bestN = n;
          best = l.rect;
        }
      }
      return best;
    }

    // Labels printed on the card: only these end a band (a poor copy gives
    // junk lines everywhere, and the Urdu itself is often read as junk).
    final label = RegExp(r'father|husband|gender|country|identity|date of', caseSensitive: false);
    // By the card's own layout (measured on the 2020 smart card, in heights
    // of the English name line): the Urdu line sits 0.3 to 2.5 heights under
    // the English one and ends 13.2 heights right of where it starts.
    Rect? band(Rect eng, double from, double to) {
      final h = eng.height;
      final top = eng.bottom + h * from;
      var bottom = eng.bottom + h * to;
      for (final l in placed) {
        final t = l.rect!.top;
        if (t > top + h * 0.8 && t < bottom && label.hasMatch(l.text)) bottom = t - h * 0.05;
      }
      bottom = math.min(bottom, read.height.toDouble());
      final right = math.min(read.width.toDouble(), eng.left + h * 13.2);
      if (bottom - top < h * 0.8 || right - eng.left < h * 3) return null;
      return Rect.fromLTRB(eng.left, top, right, bottom);
    }

    final nameLine = lineOf(parsed.name);
    final fatherLine = lineOf(parsed.fatherName, not: nameLine, below: nameLine?.bottom ?? 0);
    return (
      name: nameLine == null ? null : band(nameLine, 0.3, 2.5),
      // The father's English line not found (misread on a copy): it is
      // printed 4 heights under the name line, its Urdu under that.
      father: fatherLine != null
          ? band(fatherLine, 0.3, 2.5)
          : nameLine == null
              ? null
              : band(nameLine, 4.3, 6.5),
    );
  }

  /// The Urdu lines of [regions] cut from [pic] and made ready for the Urdu
  /// reader (null where no writing was found). Runs off the screen thread.
  static ({List<Float32List> name, List<Float32List> father}) urduTensorsSync(
      img.Image pic, ({Rect? name, Rect? father}) regions) {
    // Several cuts of one line (2026-12-23, poor cards): the writing trimmed
    // tight, the same in black and white, and the whole strip. The reader
    // reads each and the answer most cuts agree on is kept.
    List<Float32List> one(Rect? r) {
      if (r == null) return const [];
      final x = r.left.round().clamp(0, pic.width - 1), y = r.top.round().clamp(0, pic.height - 1);
      final w = math.min(pic.width - x, r.width.round()), h = math.min(pic.height - y, r.height.round());
      if (w < 16 || h < 10) return const [];
      final strip = img.copyCrop(pic, x: x, y: y, width: w, height: h);
      final tight = UrduLineReader.tighten(strip);
      if (tight == null) return const [];
      final bw = UrduLineReader.tighten(blackAndWhite(strip));
      // The strip from where the writing starts (Urdu is on the right).
      final from = (strip.width - tight.width * 1.6).round().clamp(0, strip.width - 1);
      final wide = img.copyCrop(strip, x: from, y: 0, width: strip.width - from, height: strip.height);
      return [
        UrduLineReader.tensorOf(tight),
        if (bw != null) UrduLineReader.tensorOf(bw),
        UrduLineReader.tensorOf(wide),
      ];
    }

    return (name: one(regions.name), father: one(regions.father));
  }

  /// [read] with the Urdu name / father's name read from the same picture
  /// added as labelled lines (see [CnicParserUtil.urduNameLabel]). The read
  /// is returned as it is when the picture has no boxes, no English name to
  /// find the place by, or no Urdu reader.
  static Future<CardTextRead> _withUrdu(String path, CardTextRead read, {CnicParsedResult? known}) async {
    if (kIsWeb || !read.hasBoxes || !UrduLineReader.isAvailable) return read;
    try {
      // [known]: the names another read of the same copy already gave (this
      // read only has to say where they are printed).
      var parsed = CnicParserUtil.parseCardFrontText(read.text);
      if (known != null) parsed = mergeReads(known, parsed);
      if (parsed.nameUrdu.isNotEmpty && parsed.fatherNameUrdu.isNotEmpty) return read;
      final regions = urduRegions(read, parsed);
      if (regions.name == null && regions.father == null) return read;
      final tensors = await Isolate.run(() {
        final pic = img.decodeImage(File(path).readAsBytesSync());
        if (pic == null) return (name: const <Float32List>[], father: const <Float32List>[]);
        final up = img.bakeOrientation(pic);
        // The boxes belong to a picture of the read's size.
        if (up.width != read.width || up.height != read.height) {
          return (name: const <Float32List>[], father: const <Float32List>[]);
        }
        return urduTensorsSync(up, regions);
      });
      final extra = <CardTextLine>[];
      if (tensors.name.isNotEmpty && parsed.nameUrdu.isEmpty) {
        final t = await UrduLineReader.readName(tensors.name, english: parsed.name);
        if (t.isNotEmpty) extra.add(CardTextLine('${CnicParserUtil.urduNameLabel} $t', rect: regions.name));
      }
      if (tensors.father.isNotEmpty && parsed.fatherNameUrdu.isEmpty) {
        final t = await UrduLineReader.readName(tensors.father, english: parsed.fatherName);
        if (t.isNotEmpty) extra.add(CardTextLine('${CnicParserUtil.urduFatherLabel} $t', rect: regions.father));
      }
      if (extra.isEmpty) return read;
      return CardTextRead(
          lines: [...read.lines, ...extra], width: read.width, height: read.height, upright: read.upright);
    } catch (e, st) {
      logQuiet(e, st, 'card_photo_reader#urdu');
      return read;
    }
  }

  /// Boxes around the fields of [parsed] on the picture of [read] (only when
  /// the picture was read upright). Also marks where the Urdu name / father
  /// name are printed (between the English lines): they cannot be read and
  /// are typed from there.
  static List<CardMark> marksFor(CardTextRead read, CnicParsedResult parsed, {String phone = ''}) {
    if (!read.hasBoxes) return const [];
    final marks = <CardMark>[];
    String digits(String s) => CnicParserUtil.toAsciiDigits(s).replaceAll(RegExp(r'[^0-9]'), '');
    String letters(String s) => s.toUpperCase().replaceAll(RegExp(r'[^A-Z]'), '');

    // The words of a line that make up [want] (by [norm]); whole line if
    // the words cannot be matched.
    Rect? find(String want, String Function(String) norm) {
      if (want.isEmpty) return null;
      for (final l in read.lines) {
        if (l.rect == null || !norm(l.text).contains(want)) continue;
        final w = l.words;
        for (var i = 0; i < w.length; i++) {
          var acc = '';
          for (var j = i; j < w.length; j++) {
            acc += norm(w[j].text);
            if (acc.contains(want)) {
              return w.sublist(i, j + 1).map((e) => e.rect).reduce((a, b) => a.expandToInclude(b));
            }
            if (acc.length > want.length + 4) break;
          }
        }
        return l.rect;
      }
      return null;
    }

    final cnicR = find(digits(parsed.cnic), digits);
    if (cnicR != null) marks.add(CardMark(CardMarkKind.cnic, 'CNIC', cnicR));
    final nameR = CnicParserUtil.hasUrdu(parsed.name) ? null : find(letters(parsed.name), letters);
    if (nameR != null) marks.add(CardMark(CardMarkKind.name, 'Name', nameR));
    final fatherR = CnicParserUtil.hasUrdu(parsed.fatherName) ? null : find(letters(parsed.fatherName), letters);
    if (fatherR != null) marks.add(CardMark(CardMarkKind.father, 'Father', fatherR));
    final dobR = find(digits(parsed.dob), digits);
    if (dobR != null) marks.add(CardMark(CardMarkKind.dob, 'Birth', dobR));
    if (phone.isNotEmpty) {
      for (final l in read.lines) {
        if (l.rect != null && CnicParserUtil.readMobile(l.text).phone == phone) {
          marks.add(CardMark(CardMarkKind.phone, 'Phone', l.rect!));
          break;
        }
      }
    }

    // Urdu lines: printed under the English name / father name, up to the
    // next label line. The English reader skips them.
    CardTextLine? lineAt(Rect? r) => r == null ? null : read.lines.where((l) => l.rect != null && l.rect!.overlaps(r)).firstOrNull;
    final right = read.lines
        .where((l) => l.rect != null && !l.text.toUpperCase().contains('PAKISTAN'))
        .fold<double>(0, (m, l) => math.max(m, l.rect!.right));
    Rect? urduBelow(Rect? english) {
      final eng = lineAt(english)?.rect ?? english;
      if (eng == null) return null;
      final next = read.lines
          .where((l) => l.rect != null && l.rect!.top > eng.bottom + eng.height * 0.3)
          .map((l) => l.rect!.top)
          .fold<double?>(null, (m, t) => m == null || t < m ? t : m);
      if (next == null) return null;
      final top = eng.bottom + eng.height * 0.15;
      final bottom = next - eng.height * 0.1;
      if (bottom - top < eng.height * 0.8) return null; // no room: nothing printed there
      final r = math.max(right, eng.right + eng.width * 0.6);
      return Rect.fromLTRB(eng.left, top, r, bottom);
    }

    final urduName = urduBelow(nameR);
    if (urduName != null) marks.add(CardMark(CardMarkKind.urdu, 'Urdu name', urduName));
    final urduFather = urduBelow(fatherR);
    if (urduFather != null) marks.add(CardMark(CardMarkKind.urdu, 'Urdu father', urduFather));
    return marks;
  }
}

/// The kept PowerShell reader (Windows): started once, answers one picture
/// at a time. If it stops or hangs it is started again for the next picture.
class _WinOcrWorker {
  static Process? _proc;
  static Future<Process>? _starting;
  static final List<String> _buf = [];
  static Completer<List<String>>? _waiting;
  static Future<void> _queue = Future.value();

  static Future<Process> ensure() {
    final p = _proc;
    if (p != null) return Future.value(p);
    return _starting ??= _start().whenComplete(() => _starting = null);
  }

  static Future<Process> _start() async {
    final p = await Process.start(
      'powershell',
      ['-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-Command', '-'],
    );
    p.stdout.transform(utf8.decoder).transform(const LineSplitter()).listen((line) {
      if (line == CardPhotoReader._endMarker) {
        final w = _waiting;
        _waiting = null;
        final lines = List<String>.of(_buf);
        _buf.clear();
        w?.complete(lines);
      } else {
        _buf.add(line);
      }
    }, onDone: () {
      if (identical(_proc, p)) _proc = null;
      final w = _waiting;
      _waiting = null;
      if (w != null && !w.isCompleted) w.completeError(StateError('the Windows reader stopped'));
    });
    p.stderr.drain<void>();
    p.stdin.write('${CardPhotoReader._loadLine()}\r\n');
    await p.stdin.flush();
    _proc = p;
    return p;
  }

  static void _kill() {
    final p = _proc;
    _proc = null;
    _buf.clear();
    p?.kill();
  }

  /// One picture at a time.
  static Future<List<String>> read(String path, bool allPasses) {
    final run = _queue.then((_) => _read(path, allPasses));
    _queue = run.then((_) {}, onError: (_) {});
    return run;
  }

  static Future<List<String>> _read(String path, bool allPasses) async {
    final p = await ensure();
    final c = Completer<List<String>>();
    _waiting = c;
    _buf.clear();
    p.stdin.write('${CardPhotoReader._requestLine(path, allPasses)}\r\n');
    await p.stdin.flush();
    try {
      // The first answer also waits for PowerShell to load the reader.
      return await c.future.timeout(Duration(seconds: allPasses ? 45 : 20));
    } catch (_) {
      _waiting = null;
      _kill();
      rethrow;
    }
  }
}

/// Tesseract (free, offline text reader). Windows only; used for a CHOSEN
/// photo when the Windows reader finds no CNIC / name. English only
/// (2026-12-10): its Urdu model reads the Nastaliq on cards as junk, which
/// then ended up in the name field.
class TesseractReader {
  TesseractReader._();

  static String? _exe;
  static bool _looked = false;

  @visibleForTesting
  static List<String> candidates() {
    final list = <String>[];
    try {
      final appDir = File(Platform.resolvedExecutable).parent.path;
      list.add('$appDir\\tesseract\\tesseract.exe');
    } catch (e, st) {
      logQuiet(e, st, 'card_photo_reader#tess_dir');
    }
    for (final env in ['ProgramFiles', 'ProgramFiles(x86)', 'LOCALAPPDATA']) {
      final base = Platform.environment[env];
      if (base == null || base.isEmpty) continue;
      list.add(env == 'LOCALAPPDATA' ? '$base\\Programs\\Tesseract-OCR\\tesseract.exe' : '$base\\Tesseract-OCR\\tesseract.exe');
    }
    return list;
  }

  static String? get exe {
    if (kIsWeb || !Platform.isWindows) return null;
    if (!_looked) {
      _looked = true;
      for (final p in candidates()) {
        if (File(p).existsSync()) {
          _exe = p;
          break;
        }
      }
    }
    return _exe;
  }

  static bool get isInstalled => exe != null;

  /// Languages available (kept for the tests); reading uses English only.
  static String languages(String exePath) {
    final data = '${File(exePath).parent.path}\\tessdata';
    return File('$data\\urd.traineddata').existsSync() ? 'eng+urd' : 'eng';
  }

  /// Like [read], with the place of every line (Tesseract's word table).
  static Future<CardTextRead> readLines(String imagePath) async {
    final e = exe;
    if (e == null) return const CardTextRead(error: 'Tesseract is not on this PC.');
    try {
      final res = await Process.run(
        e,
        [imagePath, 'stdout', '-l', 'eng', '--psm', '11', '--tessdata-dir', '${File(e).parent.path}\\tessdata', 'tsv'],
        stdoutEncoding: utf8,
        stderrEncoding: utf8,
      ).timeout(const Duration(seconds: 30));
      return linesOfTsv(res.stdout.toString());
    } catch (err) {
      return CardTextRead(error: 'Tesseract could not read the photo ($err).');
    }
  }

  /// Tesseract's word table as lines with places. Words on one row are one
  /// line (sparse reading gives each group of words on its own).
  @visibleForTesting
  static CardTextRead linesOfTsv(String tsv) {
    var width = 0, height = 0;
    final words = <({String text, Rect rect})>[];
    for (final row in const LineSplitter().convert(tsv).skip(1)) {
      final c = row.split('\t');
      if (c.length < 12) continue;
      final l = double.tryParse(c[6]), t = double.tryParse(c[7]), w = double.tryParse(c[8]), h = double.tryParse(c[9]);
      if (l == null || t == null || w == null || h == null) continue;
      if (c[0] == '1') {
        width = w.round();
        height = h.round();
        continue;
      }
      final text = c.sublist(11).join(' ').trim();
      if (c[0] != '5' || text.isEmpty || (double.tryParse(c[10]) ?? 0) < 20) continue;
      words.add((text: text, rect: Rect.fromLTWH(l, t, w, h)));
    }
    words.sort((a, b) => a.rect.center.dy.compareTo(b.rect.center.dy));
    final rows = <List<({String text, Rect rect})>>[];
    for (final w in words) {
      final row = rows.where((r) {
        final box = r.map((e) => e.rect).reduce((a, b) => a.expandToInclude(b));
        final h = math.min(box.height, w.rect.height);
        return (box.center.dy - w.rect.center.dy).abs() < h * 0.5 &&
            w.rect.left - box.right < h * 2.2 &&
            box.left - w.rect.right < h * 2.2;
      }).firstOrNull;
      if (row == null) {
        rows.add([w]);
      } else {
        row.add(w);
      }
    }
    final lines = <CardTextLine>[];
    for (final r in rows) {
      r.sort((a, b) => a.rect.left.compareTo(b.rect.left));
      lines.add(CardTextLine(r.map((e) => e.text).join(' '),
          rect: r.map((e) => e.rect).reduce((a, b) => a.expandToInclude(b)), words: r));
    }
    lines.sort((a, b) => a.rect!.top.compareTo(b.rect!.top));
    if (lines.isEmpty) return const CardTextRead(error: CardPhotoReader.noTextMessage);
    return CardTextRead(lines: lines, width: width, height: height);
  }

  static Future<CardPhotoReadResult> read(String imagePath) async {
    final e = exe;
    if (e == null) return const CardPhotoReadResult(text: '', error: 'Tesseract is not on this PC.');
    try {
      final res = await Process.run(
        e,
        [imagePath, 'stdout', '-l', 'eng', '--psm', '11', '--tessdata-dir', '${File(e).parent.path}\\tessdata'],
        stdoutEncoding: utf8,
        stderrEncoding: utf8,
      ).timeout(const Duration(seconds: 30));
      final text = const LineSplitter()
          .convert(res.stdout.toString())
          .map((l) => l.trim())
          .where((l) => l.isNotEmpty)
          .join('\n');
      if (text.isEmpty) return const CardPhotoReadResult(text: '', error: CardPhotoReader.noTextMessage);
      return CardPhotoReadResult(text: text);
    } catch (err) {
      return CardPhotoReadResult(text: '', error: 'Tesseract could not read the photo ($err).');
    }
  }
}
