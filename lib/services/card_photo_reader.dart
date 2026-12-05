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

import 'package:flutter/foundation.dart';
import 'package:flutter_zxing/flutter_zxing.dart' show zx, DecodeParams, Format;
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart'
    show TextRecognizer, TextRecognitionScript, InputImage;

import '../utils/cnic_parser_util.dart';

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
      if (!code.isValid) return none;
      var parsed = CnicParserUtil.parsePdf417Barcode(code.text ?? '');
      if (!parsed.isSuccess && code.rawBytes != null) {
        // Binary codes: the number may still be plain text inside the bytes.
        parsed = CnicParserUtil.parsePdf417Barcode(latin1.decode(code.rawBytes!, allowInvalid: true));
      }
      return (codeFound: true, read: parsed);
    } catch (_) {
      return none;
    }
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
