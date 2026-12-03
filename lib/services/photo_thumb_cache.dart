// lib/services/photo_thumb_cache.dart
//
// Small copies of people's photos for lists (user, 2026-12-02: the madrassa daily log took a
// long time to show student photos on teachers' phones).
//
// Why it was slow: photos are either cloud-storage links (downloaded again in full on every
// app start — nothing kept them) or base64 text inside the record (decoded at full size).
// Here each photo is shrunk ONCE to a 96 px JPEG (a few KB) and kept on the device in Hive,
// so lists show at once, also offline. The full photo is still used when it is opened.
//
// Nothing is written to any record or uploaded: this is a device-only cache.

import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:http/http.dart' as http;
import 'package:image/image.dart' as img;

class PhotoThumbCache {
  PhotoThumbCache._();

  static const String boxName = 'photo_thumbs_v1';
  static const int thumbPx = 96;
  static const int _memLimit = 400;

  static final Map<String, Uint8List> _mem = {};
  static final Map<String, Future<Uint8List?>> _pending = {};
  static Box? _box;

  /// A short key for a photo source. Base64 photos are 100 KB+ strings: hashing the whole
  /// string on every rebuild is what made long lists slow, so only length + samples are used.
  static String keyFor(String source) {
    final s = source.trim();
    final n = s.length;
    // Hive keys: at most 255 ASCII characters. Links are fingerprinted (stable FNV-1a,
    // unlike String.hashCode) plus their tail, so long storage links with tokens fit.
    if (s.startsWith('http')) {
      var h = 0x811c9dc5;
      for (final c in s.codeUnits) {
        h = ((h ^ c) * 0x01000193) & 0xffffffff;
      }
      final tail = s.substring(n > 120 ? n - 120 : 0).replaceAll(RegExp(r'[^\x20-\x7e]'), '_');
      return 'u:${h.toRadixString(16)}:$n:$tail';
    }
    String part(int at) => s.substring(at.clamp(0, n), (at + 48).clamp(0, n));
    return 'b:$n:${part(n ~/ 3)}:${part(2 * n ~/ 3)}:${part(n - 48)}';
  }

  static bool isPhoto(String? source) {
    final s = source?.trim() ?? '';
    return s.length > 64 || s.startsWith('http');
  }

  /// The small copy if it is ready (memory or device), else null.
  static Uint8List? cached(String source) {
    final key = keyFor(source);
    final hit = _mem[key];
    if (hit != null) return hit;
    final b = _box;
    if (b != null && b.isOpen) {
      final v = b.get(key);
      if (v is Uint8List) return _remember(key, v);
      if (v is List<int>) return _remember(key, Uint8List.fromList(v));
    }
    return null;
  }

  /// Makes (or loads) the small copy. Several callers for the same photo share one job.
  static Future<Uint8List?> ensure(String source) {
    final key = keyFor(source);
    final ready = cached(source);
    if (ready != null) return SynchronousFuture(ready);
    // The callback must not return the removed Future: whenComplete would then wait for
    // that Future, i.e. for itself, and never finish.
    return _pending[key] ??= _make(source, key).whenComplete(() {
      _pending.remove(key);
    });
  }

  static Future<Uint8List?> _make(String source, String key) async {
    try {
      final box = await _openBox();
      final stored = box?.get(key);
      if (stored is Uint8List) return _remember(key, stored);

      Uint8List? full;
      final s = source.trim();
      if (s.startsWith('http')) {
        final res = await http.get(Uri.parse(s)).timeout(const Duration(seconds: 20));
        if (res.statusCode != 200) return null;
        full = res.bodyBytes;
      } else {
        var clean = s.contains(',') ? s.split(',').last : s;
        clean = clean.replaceAll(RegExp(r'\s+'), '');
        full = base64Decode(base64.normalize(clean));
      }
      final thumb = await compute(shrink, full);
      if (thumb == null) return null;
      await box?.put(key, thumb);
      return _remember(key, thumb);
    } catch (e) {
      debugPrint('[PhotoThumbCache] could not make a small copy: $e');
      return null;
    }
  }

  /// Decodes [bytes] and returns a [thumbPx] JPEG (runs in an isolate where possible).
  @visibleForTesting
  static Uint8List? shrink(Uint8List bytes) {
    final decoded = img.decodeImage(bytes);
    if (decoded == null) return null;
    final small = decoded.width >= decoded.height
        ? img.copyResize(decoded, height: thumbPx)
        : img.copyResize(decoded, width: thumbPx);
    return Uint8List.fromList(img.encodeJpg(small, quality: 78));
  }

  static Uint8List _remember(String key, Uint8List v) {
    if (_mem.length >= _memLimit) _mem.remove(_mem.keys.first);
    return _mem[key] = v;
  }

  static Future<Box?> _openBox() async {
    try {
      if (_box != null && _box!.isOpen) return _box;
      _box = Hive.isBoxOpen(boxName) ? Hive.box(boxName) : await Hive.openBox(boxName);
      return _box;
    } catch (e) {
      debugPrint('[PhotoThumbCache] box not available: $e');
      return null;
    }
  }

  /// Opens the device store early so the first frame can already use it.
  static Future<void> warmUp() async => _openBox();
}

/// A round photo for lists: the small copy at once if it exists, else [placeholder] while it
/// is made (once per photo per device).
class PhotoThumb extends StatefulWidget {
  const PhotoThumb({super.key, required this.source, required this.size, required this.placeholder});

  final String source;
  final double size;
  final Widget placeholder;

  @override
  State<PhotoThumb> createState() => _PhotoThumbState();
}

class _PhotoThumbState extends State<PhotoThumb> {
  Uint8List? _bytes;
  String _key = '';

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant PhotoThumb old) {
    super.didUpdateWidget(old);
    if (!identical(old.source, widget.source) && PhotoThumbCache.keyFor(widget.source) != _key) _load();
  }

  void _load() {
    _key = PhotoThumbCache.keyFor(widget.source);
    _bytes = PhotoThumbCache.cached(widget.source);
    if (_bytes != null) return;
    final key = _key;
    PhotoThumbCache.ensure(widget.source).then((b) {
      if (mounted && key == _key && b != null) setState(() => _bytes = b);
    });
  }

  @override
  Widget build(BuildContext context) {
    final b = _bytes;
    if (b == null) return widget.placeholder;
    return ClipOval(
      child: Image.memory(
        b,
        width: widget.size,
        height: widget.size,
        fit: BoxFit.cover,
        gaplessPlayback: true,
        errorBuilder: (_, _, _) => widget.placeholder,
      ),
    );
  }
}
