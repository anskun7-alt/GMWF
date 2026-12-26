// Reads a CNIC from the BYTES of a photo, where there are no files and no
// device reader to call: the web version of the app. The engine (English
// text, barcode) is the browser's, see card_bytes_engine_web.dart; the
// steps here are plain Dart, the same parser and Urdu reader as the apps.
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show Rect;

import 'package:image/image.dart' as img;

import '../utils/cnic_parser_util.dart';
import '../utils/quiet_log.dart';
import 'card_photo_reader.dart';
import 'urdu_line_reader.dart';

/// One line the engine read: its text and place in the picture.
class CardBytesLine {
  const CardBytesLine(this.text, this.rect, [this.words = const []]);
  final String text;
  final Rect rect;
  final List<({String text, Rect rect})> words;
}

abstract class CardBytesEngine {
  /// Printed English text on a picture (JPEG bytes): the reader's own plain
  /// text (best for the details) and the lines with their places.
  Future<({String plain, List<CardBytesLine> lines})> text(Uint8List jpeg);

  /// Content of a QR / PDF417 code on a picture, or ''.
  Future<String> code(Uint8List jpeg);

  /// Makes the Urdu reader's engine ready (the browser downloads it once).
  Future<void> prepareUrdu();
}

class CardBytesReader {
  /// The long side pictures are read at: small card photos are enlarged,
  /// huge ones shrunk.
  static const readAt = 2000;

  static int _score(CnicParsedResult r) =>
      (r.cnic.isNotEmpty ? 2 : 0) + (r.name.isNotEmpty ? 1 : 0) + (r.fatherName.isNotEmpty ? 1 : 0) + (r.dob.isNotEmpty ? 1 : 0);

  /// Reads the front (printed text, then the Urdu names) and, when that
  /// gives no CNIC, the code on the back. [onStep] gets a short sentence for
  /// the screen before each slow step.
  static Future<({CnicParsedResult read, String error})> read(
    Uint8List bytes,
    CardBytesEngine engine, {
    void Function(String step)? onStep,
  }) async {
    Future<void> say(String s) async {
      onStep?.call(s);
      await Future<void>.delayed(const Duration(milliseconds: 30)); // let the screen show it
    }

    try {
      await say('Opening the photo…');
      img.Image? first;
      try {
        first = img.decodeImage(bytes);
      } catch (_) {
        first = null; // not a picture at all
      }
      if (first == null) return (read: CnicParsedResult.empty(), error: 'This file is not a picture the app can open.');
      var pic = img.bakeOrientation(first);
      final long = math.max(pic.width, pic.height);
      if (long != readAt) {
        final k = readAt / long;
        pic = img.copyResize(pic,
            width: (pic.width * k).round(),
            height: (pic.height * k).round(),
            interpolation: k > 1 ? img.Interpolation.cubic : img.Interpolation.average);
      }

      // A card lying sideways in a tall photo: the turned ways first.
      final turns = pic.height > pic.width * 1.1 ? const [270, 90, 0, 180] : const [0, 180, 270, 90];
      CnicParsedResult? best;
      var n = 0;
      // Whether any read saw the labels of a card's FRONT.
      var frontSeen = false;
      // One way up, one kind of copy: read it, with the Urdu names when the
      // number was found.
      Future<CnicParsedResult> pass(img.Image copy) async {
        final got = await engine.text(img.encodeJpg(copy, quality: 92));
        final read = CardTextRead(
          lines: [for (final l in got.lines) CardTextLine(l.text, rect: l.rect, words: l.words)],
          width: copy.width,
          height: copy.height,
        );
        // The placed lines hold only words the reader is fairly sure of:
        // they are read first. Its plain text (every word, unsure ones too:
        // measured 2026-12-23, it gave a wrong digit and junk names) is
        // used only when the lines give no card number.
        var parsed = CnicParserUtil.parseCardFrontText(read.text);
        if (parsed.cnic.isEmpty && got.plain.trim().isNotEmpty) {
          parsed = CnicParserUtil.parseCardFrontText(
              CardPhotoReader.joinReads([read.text, got.plain].where((t) => t.trim().isNotEmpty).toList()));
        }
        // A name needs the FRONT of a card around it: on the back, or on a
        // noisy copy, a "name" with no front label near it is noise.
        final front = RegExp(r'father|husband|identity\s*number|date\s*of\s*birth', caseSensitive: false)
            .hasMatch('${read.text}\n${got.plain}');
        if (front) frontSeen = true;
        if (!front && parsed.name.isNotEmpty) {
          parsed = CnicParsedResult(cnic: parsed.cnic, name: '', dob: parsed.dob, cnicDoubt: parsed.cnicDoubt,
              isSuccess: parsed.isSuccess, rawText: parsed.rawText);
        }
        return parsed.cnic.isEmpty ? parsed : _urdu(copy, read, parsed, engine, say);
      }

      String asText(CnicParsedResult r) => [
            if (r.cnicDoubt.isNotEmpty) '${CnicParserUtil.cnicDoubtLabel} ${r.cnicDoubt}',
            if (r.name.isNotEmpty && !CnicParserUtil.hasUrdu(r.name)) ...['Name', r.name],
            if (r.nameUrdu.isNotEmpty) '${CnicParserUtil.urduNameLabel} ${r.nameUrdu}',
            if (CnicParserUtil.hasUrdu(r.name)) '${CnicParserUtil.urduNameLabel} ${r.name}',
            if (r.fatherName.isNotEmpty && !CnicParserUtil.hasUrdu(r.fatherName)) ...['Father Name', r.fatherName],
            if (r.fatherNameUrdu.isNotEmpty) '${CnicParserUtil.urduFatherLabel} ${r.fatherNameUrdu}',
            if (CnicParserUtil.hasUrdu(r.fatherName)) '${CnicParserUtil.urduFatherLabel} ${r.fatherName}',
            if (r.cnic.isNotEmpty) ...['Identity Number', r.cnic],
            if (r.dob.isNotEmpty) ...['Date of Birth', r.dob],
          ].join('\n');

      for (final turn in turns) {
        n++;
        await say(n == 1 ? 'Reading the card (the first time the reader is downloaded)…' : 'Reading the card turned (try $n of 4)…');
        // 1. Cut to the card and enlarged, in colour: best for a real card.
        final colour = CardPhotoReader.cleanCopyImage(pic, turn: turn, colour: true, long: readAt);
        var parsed = await pass(colour);
        // 2. Not everything found: the same in black and white (photocopies,
        //    faded cards). Both reads are joined; two different numbers are
        //    reported, never silently picked.
        if (_score(parsed) < 5 && (parsed.cnic.isNotEmpty || n == 1 || turn == turns.first)) {
          await say('Reading a cleaned copy (poor photo or photocopy)…');
          final bw = await pass(CardPhotoReader.blackAndWhite(colour));
          if (_score(bw) > 0) {
            parsed = CnicParserUtil.parseCardFrontText(
                CardPhotoReader.joinReads([asText(parsed), asText(bw)].where((t) => t.isNotEmpty).toList()));
          }
        }
        if (best == null || _score(parsed) > _score(best)) best = parsed;
        if (parsed.cnic.isNotEmpty) break; // this is the way up
      }

      if (best == null || best.cnic.isEmpty) {
        await say('Looking for the code on the back…');
        final content = await engine.code(img.encodeJpg(pic, quality: 92));
        if (content.isNotEmpty) {
          final fromCode = CnicParserUtil.parsePdf417Barcode(content);
          if (fromCode.isSuccess) {
            best = best == null ? fromCode : CardPhotoReader.mergeReads(fromCode, best);
          } else if (best == null || (best.cnic.isEmpty && best.name.isEmpty)) {
            return (
              read: CnicParsedResult.empty(),
              error: 'A code was found on the card, but it holds no readable CNIC. Use a photo of the FRONT of the card.'
            );
          }
        }
      }
      // A number with no card front around it is the small print on the BACK.
      // Measured 2026-12-23: the browser's reader gave 30603 for 34603 there,
      // with nothing to show the digit was wrong. The code printed beside it
      // holds the true number: it confirms or corrects; without it the
      // number is not used.
      if (best != null && best.cnic.isNotEmpty && !frontSeen) {
        await say('Checking the number against the code on the back…');
        var content = await engine.code(img.encodeJpg(pic, quality: 92));
        if (content.isEmpty) {
          content = await engine.code(
              img.encodeJpg(CardPhotoReader.cleanCopyImage(pic, colour: true, long: 2400), quality: 92));
        }
        final checked = confirmByCode(best.cnic, content);
        if (checked == null) {
          return (
            read: CnicParsedResult.empty(),
            error: 'This looks like the BACK of the card, and its small printed number could not be confirmed. '
                'Use a photo of the FRONT of the card.'
          );
        }
        best = CnicParsedResult(cnic: checked, name: '', isSuccess: true, rawText: best.rawText);
      }

      // No number: what else was "read" on such a photo is mostly noise, so
      // nothing is filled in.
      if (best == null || best.cnic.isEmpty) {
        return (
          read: CnicParsedResult.empty(),
          error: 'The card number could not be read on this photo. Take it again: front of the card, flat, filling the photo, '
              'good light, no glare.'
        );
      }
      return (read: best, error: '');
    } catch (e, st) {
      logQuiet(e, st, 'card_bytes_reader#read');
      return (
        read: CnicParsedResult.empty(),
        error: 'The card reader could not start. Check the internet connection (the reader is downloaded the first '
            'time), then try again.'
      );
    }
  }

  /// The card number [readCnic] (read from print) checked against the
  /// [content] of the card's own code: the same number when the code holds
  /// it, the code's number when the print differs from it in one or two
  /// digits, null when the code does not confirm it.
  static String? confirmByCode(String readCnic, String content) {
    final want = CnicParserUtil.toAsciiDigits(readCnic).replaceAll(RegExp(r'[^0-9]'), '');
    if (want.length != 13 || content.trim().isEmpty) return null;
    final parsed = CnicParserUtil.parsePdf417Barcode(content);
    final digits = CnicParserUtil.toAsciiDigits(content).replaceAll(RegExp(r'[^0-9]'), '');
    if (digits.contains(want)) return CnicParserUtil.formatCnic(want);
    final candidates = <String>[
      if (parsed.isSuccess) parsed.cnic.replaceAll(RegExp(r'[^0-9]'), ''),
      for (var i = 0; i + 13 <= digits.length; i++) digits.substring(i, i + 13),
    ];
    String? close;
    var closeDiff = 3;
    for (final c in candidates) {
      if (c.length != 13) continue;
      var diff = 0;
      for (var i = 0; i < 13; i++) {
        if (c[i] != want[i]) diff++;
      }
      if (diff < closeDiff) {
        closeDiff = diff;
        close = c;
      }
    }
    return close == null ? null : CnicParserUtil.formatCnic(close);
  }

  static Future<CnicParsedResult> _urdu(img.Image up, CardTextRead read, CnicParsedResult parsed,
      CardBytesEngine engine, Future<void> Function(String) say) async {
    if (!UrduLineReader.isAvailable) return parsed;
    try {
      final regions = CardPhotoReader.urduRegions(read, parsed);
      if (regions.name == null && regions.father == null) return parsed;
      final tensors = CardPhotoReader.urduTensorsSync(up, regions);
      if (tensors.name.isEmpty && tensors.father.isEmpty) return parsed;
      await say('Reading the Urdu name (the first time the Urdu reader is downloaded)…');
      await engine.prepareUrdu();
      final name = await UrduLineReader.readName(tensors.name, english: parsed.name);
      final father = await UrduLineReader.readName(tensors.father, english: parsed.fatherName);
      if (name.isEmpty && father.isEmpty) return parsed;
      return CnicParserUtil.parseCardFrontText([
        if (parsed.cnicDoubt.isNotEmpty) '${CnicParserUtil.cnicDoubtLabel} ${parsed.cnicDoubt}',
        if (parsed.name.isNotEmpty) ...['Name', parsed.name],
        if (parsed.fatherName.isNotEmpty) ...['Father Name', parsed.fatherName],
        if (parsed.cnic.isNotEmpty) ...['Identity Number', parsed.cnic],
        if (parsed.dob.isNotEmpty) ...['Date of Birth', parsed.dob],
        if (name.isNotEmpty) '${CnicParserUtil.urduNameLabel} $name',
        if (father.isNotEmpty) '${CnicParserUtil.urduFatherLabel} $father',
      ].join('\n'));
    } catch (e, st) {
      logQuiet(e, st, 'card_bytes_reader#urdu');
      return parsed; // the English read stands
    }
  }
}
