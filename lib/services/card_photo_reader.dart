// lib/services/card_photo_reader.dart
//
// Reads the text on a PHOTO of an identity card with the text reader built
// into Windows (Windows.Media.Ocr), through PowerShell — no extra package and
// nothing sent over the internet (user, 2026-12-03: "Windows reader for now").
//
// Limits: Windows has an English reader on every PC; it has NO Urdu reader at
// all, so Urdu names on a card are not read and are typed by hand. Tesseract
// (with Urdu) is the option to look at in a later update.
//
// The text it returns goes to CnicParserUtil.parseCardFrontText, and the user
// always checks the result before it goes into a form.

import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter_zxing/flutter_zxing.dart' show zx, DecodeParams, Format;
import 'package:image/image.dart' as img;
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart'
    show TextRecognizer, TextRecognitionScript, InputImage;

import '../utils/cnic_parser_util.dart';
import '../utils/quiet_log.dart';

class CardPhotoReadResult {
  const CardPhotoReadResult({required this.text, this.error = ''});
  final String text;

  /// Plain-language reason when nothing could be read.
  final String error;
  bool get ok => error.isEmpty && text.trim().isNotEmpty;
}

class CardPhotoReader {
  CardPhotoReader._();

  /// Photo reading needs Windows (the desktop app).
  static bool get isAvailable => !kIsWeb && Platform.isWindows;

  /// Barcode / QR reading (flutter_zxing) also works on phones (2026-12-03: on a
  /// phone the scan box only offered typing). Text reading stays Windows-only.
  static bool get canReadCode => !kIsWeb && (Platform.isWindows || Platform.isAndroid || Platform.isIOS);

  /// A phone / tablet: the camera reads the code on the BACK of the card.
  static bool get isPhone => !kIsWeb && (Platform.isAndroid || Platform.isIOS);

  /// Picture types Windows can open for reading.
  static const imageExtensions = ['jpg', 'jpeg', 'png', 'bmp', 'gif', 'tif', 'tiff', 'heic', 'webp'];

  /// PowerShell script that prints the lines read from [imagePath], one per
  /// line, UTF-8. Errors are printed as one line starting with "ERROR:".
  @visibleForTesting
  static String buildScript(String imagePath) {
    final p = imagePath.replaceAll("'", "''");
    return '''
\$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
try {
  Add-Type -AssemblyName System.Runtime.WindowsRuntime
  \$asTask = ([System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
    \$_.Name -eq 'AsTask' -and \$_.GetParameters().Count -eq 1 -and \$_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1'
  })[0]
  function Wait-Op(\$op, [Type]\$t) {
    \$task = \$asTask.MakeGenericMethod(\$t).Invoke(\$null, @(\$op))
    [void]\$task.Wait(-1)
    \$task.Result
  }
  [void][Windows.Storage.StorageFile, Windows.Storage, ContentType = WindowsRuntime]
  [void][Windows.Media.Ocr.OcrEngine, Windows.Foundation, ContentType = WindowsRuntime]
  [void][Windows.Graphics.Imaging.BitmapDecoder, Windows.Graphics, ContentType = WindowsRuntime]
  [void][Windows.Globalization.Language, Windows.Globalization, ContentType = WindowsRuntime]

  \$engine = [Windows.Media.Ocr.OcrEngine]::TryCreateFromLanguage([Windows.Globalization.Language]::new('en-US'))
  if (\$null -eq \$engine) { \$engine = [Windows.Media.Ocr.OcrEngine]::TryCreateFromUserProfileLanguages() }
  if (\$null -eq \$engine) { Write-Output 'ERROR:NOENGINE'; exit 0 }

  \$file = Wait-Op ([Windows.Storage.StorageFile]::GetFileFromPathAsync('$p')) ([Windows.Storage.StorageFile])
  \$stream = Wait-Op (\$file.OpenAsync([Windows.Storage.FileAccessMode]::Read)) ([Windows.Storage.Streams.IRandomAccessStream])
  \$decoder = Wait-Op ([Windows.Graphics.Imaging.BitmapDecoder]::CreateAsync(\$stream)) ([Windows.Graphics.Imaging.BitmapDecoder])

  # Phone photos: turn upright (EXIF) and fit the reader's size limit.
  # Webcam stills (1280 x 720): card text is only ~10 px tall, too small for
  # the reader, so small pictures are enlarged 2x first.
  \$max = [Windows.Media.Ocr.OcrEngine]::MaxImageDimension
  \$long = [double][Math]::Max(\$decoder.OrientedPixelWidth, \$decoder.OrientedPixelHeight)
  \$target = if (\$long -lt 2400) { \$long * 2 } else { \$long }
  \$scale = [Math]::Min(\$target, [double]\$max) / \$long

  function Read-Pass([bool]\$flip) {
    \$tf = New-Object Windows.Graphics.Imaging.BitmapTransform
    if ([Math]::Abs(\$scale - 1.0) -gt 0.01) {
      # The transform works on the stored (not yet turned) size.
      \$tf.ScaledWidth = [uint32][Math]::Floor(\$decoder.PixelWidth * \$scale)
      \$tf.ScaledHeight = [uint32][Math]::Floor(\$decoder.PixelHeight * \$scale)
      \$tf.InterpolationMode = [Windows.Graphics.Imaging.BitmapInterpolationMode]::Fant
    }
    if (\$flip) { \$tf.Flip = [Windows.Graphics.Imaging.BitmapFlip]::Horizontal }
    \$bmp = Wait-Op (\$decoder.GetSoftwareBitmapAsync(
        [Windows.Graphics.Imaging.BitmapPixelFormat]::Bgra8,
        [Windows.Graphics.Imaging.BitmapAlphaMode]::Premultiplied,
        \$tf,
        [Windows.Graphics.Imaging.ExifOrientationMode]::RespectExifOrientation,
        [Windows.Graphics.Imaging.ColorManagementMode]::DoNotColorManage)) ([Windows.Graphics.Imaging.SoftwareBitmap])
    \$res = Wait-Op (\$engine.RecognizeAsync(\$bmp)) ([Windows.Media.Ocr.OcrResult])
    ,@(\$res.Lines | ForEach-Object { \$_.Text })
  }

  # Some webcams save mirrored pictures, and a mirrored picture still gives
  # garbled "text", so both ways are read; the app keeps the one with more
  # card details (parseOutput).
  foreach (\$l in (Read-Pass \$false)) { Write-Output \$l }
  Write-Output '$_flipMarker'
  foreach (\$l in (Read-Pass \$true)) { Write-Output \$l }
  \$stream.Dispose()
} catch {
  Write-Output ('ERROR:' + \$_.Exception.Message)
}
''';
  }

  /// Reads the text on the photo at [imagePath] (English only).
  static Future<CardPhotoReadResult> readText(String imagePath) async {
    if (isPhone) return _readTextPhone(imagePath);
    if (!isAvailable) {
      return const CardPhotoReadResult(text: '', error: 'Reading a card photo works in the Windows app only.');
    }
    if (!File(imagePath).existsSync()) {
      return const CardPhotoReadResult(text: '', error: 'The photo file was not found.');
    }
    try {
      final res = await Process.run(
        'powershell',
        ['-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-Command', buildScript(imagePath)],
        stdoutEncoding: utf8,
        stderrEncoding: utf8,
      ).timeout(const Duration(seconds: 40));
      return parseOutput(res.stdout.toString());
    } catch (e) {
      return CardPhotoReadResult(text: '', error: 'Windows could not read the photo ($e).');
    }
  }

  /// Phones: Google ML Kit text reader (on the phone, nothing sent online;
  /// English / Latin letters only, like Windows).
  static TextRecognizer? _phoneReader;
  static Future<CardPhotoReadResult> _readTextPhone(String imagePath) async {
    if (!File(imagePath).existsSync()) {
      return const CardPhotoReadResult(text: '', error: 'The photo file was not found.');
    }
    try {
      _phoneReader ??= TextRecognizer(script: TextRecognitionScript.latin);
      final r = await _phoneReader!.processImage(InputImage.fromFilePath(imagePath));
      final text = r.blocks.expand((b) => b.lines).map((l) => l.text).where((t) => t.trim().isNotEmpty).join('\n');
      if (text.isEmpty) {
        return const CardPhotoReadResult(
          text: '',
          error: 'No text found on the photo. Take it again: card flat, filling the photo, good light, no glare.',
        );
      }
      return CardPhotoReadResult(text: text);
    } catch (e) {
      return CardPhotoReadResult(text: '', error: 'The phone could not read the photo ($e).');
    }
  }

  /// Turns the script's output into a result.
  @visibleForTesting
  static CardPhotoReadResult parseOutput(String out) {
    final lines = const LineSplitter().convert(out).map((l) => l.trimRight()).toList();
    final err = lines.where((l) => l.startsWith('ERROR:')).firstOrNull;
    if (err != null) {
      final why = err.substring(6).trim();
      if (why == 'NOENGINE') {
        return const CardPhotoReadResult(
          text: '',
          error: 'This PC has no Windows text reader. Add English in Windows Settings › Time & language › Language.',
        );
      }
      return CardPhotoReadResult(text: '', error: 'Windows could not read the photo: $why');
    }
    // Normal read first, then (after the marker) the mirrored one.
    final cut = lines.indexOf(_flipMarker);
    String join(Iterable<String> ls) => ls.where((l) => l.trim().isNotEmpty).join('\n');
    final normal = join(cut < 0 ? lines : lines.take(cut));
    final flipped = cut < 0 ? '' : join(lines.skip(cut + 1));
    final text = _score(flipped) > _score(normal) ? flipped : normal;
    if (text.isEmpty) {
      return const CardPhotoReadResult(
        text: '',
        error: 'No text found on the photo. Take it again: card flat, filling the photo, good light, no glare.',
      );
    }
    return CardPhotoReadResult(text: text);
  }

  /// Reads the barcode / QR code on a card picture (back of the card):
  /// QR (smart cards) and PDF417 (older cards), also when mirrored.
  /// [codeFound] is true when a code was decoded at all; [read] holds the
  /// CNIC when the code carries a readable one (some codes are encrypted).
  static Future<({bool codeFound, CnicParsedResult read})> readCode(String imagePath) async {
    const none = (codeFound: false, read: CnicParsedResult(cnic: '', name: ''));
    if (!canReadCode) return none;
    try {
      // The reader decodes the whole picture in Dart and then searches it
      // (tryHarder): seconds of work per camera still. On the screen's own
      // thread that froze the live camera and could crash phones, so it runs
      // in a background isolate (2026-12-08).
      final code = await Isolate.run(() => _readCodeInBackground(imagePath));
      if (!code.valid) return none;
      var parsed = CnicParserUtil.parsePdf417Barcode(code.text ?? '');
      if (!parsed.isSuccess && code.raw != null) {
        // Binary codes: the number may still be plain text inside the bytes.
        parsed = CnicParserUtil.parsePdf417Barcode(latin1.decode(code.raw!, allowInvalid: true));
      }
      return (codeFound: true, read: parsed);
    } catch (_) {
      return none;
    }
  }

  /// Runs inside a background isolate: plain values only go back.
  static Future<({bool valid, String? text, Uint8List? raw})> _readCodeInBackground(String imagePath) async {
    final code = await zx.readBarcodeImagePathString(
      imagePath,
      DecodeParams(
        // Any code: QR, PDF417, and plain barcodes (Code 128 / 39 …) that
        // some cards and printed slips carry.
        format: Format.any,
        tryHarder: true,
        tryRotate: true,
        tryInverted: true,
        maxSize: 2600, // keep webcam stills at full size: codes are fine detail
      ),
    );
    return (valid: code.isValid, text: code.text, raw: code.rawBytes);
  }

  /// Card shape (85.6 × 54 mm) and how much of the camera picture's width
  /// the frame drawn over the live picture takes.
  static const cardAspect = 85.6 / 54;
  static const guideWidthFactor = 0.78;

  /// Gets a camera still ready for reading, in a background isolate
  /// (2026-12-08). Turns it upright (phone photos), cuts it to the card frame
  /// the user sees over the live picture (with a margin) when [boxAspect]
  /// (width / height of the picture area on screen) is given, enlarges a
  /// small cut so card text is big enough for the reader, and mirrors it when
  /// [mirror]. Returns the new picture's path, or null when the still could
  /// not be prepared (then read the original).
  static Future<String?> prepareStill(String path, {double? boxAspect, bool mirror = false}) async {
    if (kIsWeb) return null;
    try {
      return await Isolate.run(() => prepareStillSync(path, boxAspect: boxAspect, mirror: mirror));
    } catch (_) {
      return null;
    }
  }

  /// Same as [prepareStill], on the calling thread (tests).
  @visibleForTesting
  static String? prepareStillSync(String path, {double? boxAspect, bool mirror = false}) {
    final bytes = File(path).readAsBytesSync();
    var pic = img.decodeImage(bytes);
    if (pic == null) return null;
    pic = img.bakeOrientation(pic);
    if (boxAspect != null && boxAspect > 0) {
      final r = cardCropRect(pic.width, pic.height, boxAspect);
      pic = img.copyCrop(pic, x: r.x, y: r.y, width: r.w, height: r.h);
    }
    // Card text on a cut from a 1080p still is small; readers need ~16 px
    // letters. Enlarge to at least 1800 px on the long side.
    final long = math.max(pic.width, pic.height);
    if (long < 1800) {
      final f = 1800 / long;
      pic = img.copyResize(pic,
          width: (pic.width * f).round(), height: (pic.height * f).round(), interpolation: img.Interpolation.cubic);
    }
    if (mirror) pic = img.flipHorizontal(pic);
    final out = '${path}_read.jpg';
    File(out).writeAsBytesSync(img.encodeJpg(pic, quality: 95));
    return out;
  }

  /// The part of a still of [w] × [h] that shows the card frame: the live
  /// picture fills a box of [boxAspect] (cut to cover it), and the frame is
  /// [guideWidthFactor] of the box's width, centred. A wide margin is kept
  /// (people rarely hold the card exactly in the frame).
  @visibleForTesting
  static ({int x, int y, int w, int h}) cardCropRect(int w, int h, double boxAspect) {
    // What of the still is visible in the box.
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

  // ── Sharpness check + black-and-white copy (user, 2026-12-08) ──
  //
  // A webcam still of a card held far away is blurry and its letters ~10 px
  // tall: no reader gets anything from it. The app measures how sharp the
  // card part of a picture is, says "too blurry, hold it closer" instead of
  // "no text found", and gives the reader a black-and-white copy as a second
  // try (on a real webcam still it found "PAKISTAN" where the colour one gave
  // nothing).

  /// Below this a picture counts as blurry (variance of the edge filter on a
  /// grey, contrast-stretched copy 800 px wide). Measured 2026-12-08: a real
  /// unreadable webcam still of a card ~173; a drawn card on a webcam-sized
  /// picture 849 sharp, 353 slightly soft, 94 blurred. Only used to explain a
  /// read that found nothing, never to refuse a picture.
  static const blurryBelow = 250.0;

  /// How sharp [pic] is: higher = sharper. Contrast is stretched first, so a
  /// dull picture is not taken for a blurry one.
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

  /// Black-and-white copy: each pixel against the average of its
  /// neighbourhood (works under uneven light and on the card's green pattern).
  @visibleForTesting
  static img.Image blackAndWhite(img.Image pic) {
    final g = img.normalize(img.grayscale(img.Image.from(pic)), min: 0, max: 255);
    final w = g.width, h = g.height;
    // Running sums: any box average in constant time.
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

  /// Reads the FRONT of a card from a photo: cut to the card frame when
  /// [boxAspect] is given, mirrored when [mirror], sharpness measured, then
  /// read in colour and (Windows) in black and white; the read with more card
  /// details wins. When nothing is found on a blurry picture the error says
  /// so. [preparedPath] (when not null) is the cut picture, for the barcode
  /// reader; the caller deletes it.
  /// [quick] (live camera, a new still every moment): skips the
  /// black-and-white Windows retry and gives Tesseract the colour cut only.
  /// [sharpness] is returned for the live picture check (null = unknown).
  static Future<({CardPhotoReadResult res, bool blurry, double? sharpness, String? preparedPath})> readCardFront(
    String path, {
    double? boxAspect,
    bool mirror = false,
    bool quick = false,
  }) async {
    ({String path, String? clean, double sharpness})? prep;
    if (!kIsWeb) {
      try {
        prep = await Isolate.run(
            () => _prepareForReading(path, boxAspect: boxAspect, mirror: mirror, clean: isAvailable && !quick));
      } catch (_) {
        prep = null;
      }
    }
    final blurry = prep != null && prep.sharpness < blurryBelow;
    try {
      var res = await readText(prep?.path ?? path);
      void keepBetter(CardPhotoReadResult other) {
        if (_score(other.text) > _score(res.text) || (!res.ok && other.ok)) res = other;
      }

      if (prep?.clean != null && _score(res.text) < 2) keepBetter(await readText(prep!.clean!));
      // Still no CNIC / name: Tesseract (also reads Urdu) when it is on this PC.
      if (_score(res.text) < 2 && TesseractReader.isInstalled) {
        keepBetter(await TesseractReader.read(prep?.path ?? path));
        if (prep?.clean != null && _score(res.text) < 2) keepBetter(await TesseractReader.read(prep!.clean!));
      }
      if (!res.ok && blurry && (res.error.isEmpty || res.error.startsWith('No text found'))) {
        res = const CardPhotoReadResult(text: '', error: blurryMessage);
      }
      return (res: res, blurry: blurry, sharpness: prep?.sharpness, preparedPath: prep?.path);
    } finally {
      final clean = prep?.clean;
      if (clean != null) {
        try {
          File(clean).deleteSync();
        } catch (e, st) {
          logQuiet(e, st, 'card_photo_reader#bw_delete');
        }
      }
    }
  }

  static const blurryMessage =
      'The picture is too blurry to read. Hold the card closer so it fills the frame, keep it still for a moment, '
      'in good light without glare.';

  /// Background isolate: cut / enlarge / mirror ([prepareStillSync]), the
  /// sharpness of the cut, and a black-and-white copy when [clean].
  static ({String path, String? clean, double sharpness}) _prepareForReading(
    String path, {
    double? boxAspect,
    bool mirror = false,
    bool clean = true,
  }) {
    final bytes = File(path).readAsBytesSync();
    var pic = img.decodeImage(bytes);
    if (pic == null) throw StateError('not a picture');
    pic = img.bakeOrientation(pic);
    if (boxAspect != null && boxAspect > 0) {
      final r = cardCropRect(pic.width, pic.height, boxAspect);
      pic = img.copyCrop(pic, x: r.x, y: r.y, width: r.w, height: r.h);
    }
    final sharpness = sharpnessOf(pic);
    final long = math.max(pic.width, pic.height);
    if (long < 1800) {
      final f = 1800 / long;
      pic = img.copyResize(pic,
          width: (pic.width * f).round(), height: (pic.height * f).round(), interpolation: img.Interpolation.cubic);
    }
    if (mirror) pic = img.flipHorizontal(pic);
    final out = '${path}_read.jpg';
    File(out).writeAsBytesSync(img.encodeJpg(pic, quality: 95));
    String? cleanPath;
    if (clean) {
      // Big enough that the Windows reader does not enlarge it again.
      var big = pic;
      final l = math.max(big.width, big.height);
      if (l < 2400) {
        final f = 2400 / l;
        big = img.copyResize(big,
            width: (big.width * f).round(), height: (big.height * f).round(), interpolation: img.Interpolation.cubic);
      }
      cleanPath = '${path}_bw.png';
      File(cleanPath).writeAsBytesSync(img.encodePng(blackAndWhite(big)));
    }
    return (path: out, clean: cleanPath, sharpness: sharpness);
  }

  static const _flipMarker = '===GMWF-FLIPPED===';

  /// How many card details a read gives (CNIC counts double); a garbled
  /// mirror read scores 0.
  static int _score(String text) {
    if (text.isEmpty) return 0;
    final r = CnicParserUtil.parseCardFrontText(text);
    return (r.cnic.isNotEmpty ? 2 : 0) +
        (r.name.isNotEmpty ? 1 : 0) +
        (r.fatherName.isNotEmpty ? 1 : 0) +
        (r.dob.isNotEmpty ? 1 : 0);
  }

  /// Joins reads of several frames of the same card (live camera): each field
  /// keeps the first value found. One frame may catch the name, another the
  /// number.
  static CnicParsedResult mergeReads(CnicParsedResult a, CnicParsedResult b) {
    String pick(String x, String y) => x.isNotEmpty ? x : y;
    final cnic = pick(a.cnic, b.cnic);
    return CnicParsedResult(
      cnic: cnic,
      name: pick(a.name, b.name),
      nameUrdu: pick(a.nameUrdu, b.nameUrdu),
      fatherName: pick(a.fatherName, b.fatherName),
      dob: pick(a.dob, b.dob),
      rawText: [a.rawText, b.rawText].where((t) => t.isNotEmpty).join('\n---\n'),
      isSuccess: cnic.isNotEmpty,
    );
  }

  /// A live read is complete when the CNIC and the name are both found
  /// (father name / birth date are extras the user can type).
  static bool isComplete(CnicParsedResult r) => r.cnic.isNotEmpty && r.name.isNotEmpty;

}

/// Tesseract (free, offline text reader that also knows Urdu; user,
/// 2026-12-08: "add tesseract as well"). Windows only, used as the second
/// reader after the Windows one when that finds no CNIC / name. Looked for in
/// the app's own folder (`<app>\tesseract\tesseract.exe`, shipped by the
/// installer when present) and in the normal install folder. Without it the
/// app works as before. Nothing is sent online.
class TesseractReader {
  TesseractReader._();

  static String? _exe;
  static bool _looked = false;

  /// Folders searched, in order.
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

  /// The tesseract.exe found on this PC, or null.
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

  /// Languages to read with: English, plus Urdu when its data file is there.
  static String languages(String exePath) {
    final data = '${File(exePath).parent.path}\\tessdata';
    return File('$data\\urd.traineddata').existsSync() ? 'eng+urd' : 'eng';
  }

  /// Reads the text on [imagePath]. Same result shape as the Windows reader.
  static Future<CardPhotoReadResult> read(String imagePath) async {
    final e = exe;
    if (e == null) return const CardPhotoReadResult(text: '', error: 'Tesseract is not on this PC.');
    try {
      final res = await Process.run(
        e,
        // psm 11: scattered text (a card has short fields all over it).
        [imagePath, 'stdout', '-l', languages(e), '--psm', '11', '--tessdata-dir', '${File(e).parent.path}\\tessdata'],
        stdoutEncoding: utf8,
        stderrEncoding: utf8,
      ).timeout(const Duration(seconds: 40));
      final text = const LineSplitter()
          .convert(res.stdout.toString())
          .map((l) => l.trim())
          .where((l) => l.isNotEmpty)
          .join('\n');
      if (text.isEmpty) {
        return const CardPhotoReadResult(
          text: '',
          error: 'No text found on the photo. Take it again: card flat, filling the photo, good light, no glare.',
        );
      }
      return CardPhotoReadResult(text: text);
    } catch (err) {
      return CardPhotoReadResult(text: '', error: 'Tesseract could not read the photo ($err).');
    }
  }
}
