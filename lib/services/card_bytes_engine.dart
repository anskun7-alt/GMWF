// The browser's card readers (web), or nothing (the apps use their own).
export 'card_bytes_engine_stub.dart' if (dart.library.js_interop) 'card_bytes_engine_web.dart';
