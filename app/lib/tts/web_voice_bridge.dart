/// Barrel xuất cầu nối giọng nói trình duyệt (stub trên native, `dart:js_interop` trên Web).
library;

export 'web_voice_bridge_stub.dart'
    if (dart.library.js_interop) 'web_voice_bridge_web.dart';
