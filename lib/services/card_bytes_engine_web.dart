// Web: the readers in web/cardread (served with the app, nothing from
// outside sites), called through web/cardread/gmwf_cardread.js.
import 'dart:convert';
import 'dart:js_interop';
import 'dart:typed_data';
import 'dart:ui' show Rect;

import 'card_bytes_reader.dart';

@JS('gmwfCardRead')
external _CardRead? get _cardRead;

extension type _CardRead._(JSObject _) implements JSObject {
  external JSPromise<JSString> text(JSUint8Array bytes);
  external JSPromise<JSString> code(JSUint8Array bytes);
  external JSPromise<JSAny?> urduEngine();
}

CardBytesEngine? browserCardEngine() => _cardRead == null ? null : _BrowserEngine();

class _BrowserEngine implements CardBytesEngine {
  static Future<void>? _urdu;

  @override
  Future<({String plain, List<CardBytesLine> lines})> text(Uint8List jpeg) async {
    final json = (await _cardRead!.text(jpeg.toJS).toDart).toDart;
    Rect box(Map m) => Rect.fromLTRB(
        (m['x0'] as num).toDouble(), (m['y0'] as num).toDouble(), (m['x1'] as num).toDouble(), (m['y1'] as num).toDouble());
    final got = jsonDecode(json) as Map;
    final lines = [
      for (final l in got['lines'] as List)
        CardBytesLine(l['text'] as String, box(l as Map), [
          for (final w in (l['words'] as List? ?? const [])) (text: w['text'] as String, rect: box(w as Map)),
        ]),
    ];
    return (plain: (got['text'] as String?) ?? '', lines: lines);
  }

  @override
  Future<String> code(Uint8List jpeg) async => (await _cardRead!.code(jpeg.toJS).toDart).toDart;

  @override
  Future<void> prepareUrdu() => _urdu ??= _cardRead!.urduEngine().toDart.then((_) {}, onError: (Object e) {
        _urdu = null;
        throw e;
      });
}
