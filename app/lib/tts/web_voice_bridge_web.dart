/// Cầu nối `dart:js_interop` gọi Web Audio API, SpeechSynthesis và SpeechRecognition
/// trong `web/index.html` (`window.vvWebVoice`) khi chạy Flutter Web.
library;

import 'dart:convert';
import 'dart:js_interop';
import 'dart:typed_data';

@JS('vvWebVoice.playWav')
external JSPromise<JSBoolean>? _jsPlayWav(JSUint8Array wav, JSNumber seconds);

@JS('vvWebVoice.stopAudio')
external void _jsStopAudio();

@JS('vvWebVoice.speakText')
external JSPromise<JSBoolean>? _jsSpeakText(
  JSString text,
  JSNumber rate,
  JSString lang,
);

@JS('vvWebVoice.startListening')
external JSBoolean? _jsStartListening(
  JSString lang,
  JSFunction onStatus,
  JSFunction onResult,
);

@JS('vvWebVoice.stopListening')
external void _jsStopListening();

Future<bool> playWebWav(Uint8List wav, double seconds) async {
  try {
    final promise = _jsPlayWav(wav.toJS, seconds.toJS);
    if (promise == null) return false;
    final res = await promise.toDart;
    return res.toDart;
  } catch (_) {
    return false;
  }
}

Future<void> stopWebAudio() async {
  try {
    _jsStopAudio();
  } catch (_) {}
}

Future<bool> speakWebText(
  String text, {
  double speed = 1.0,
  String lang = 'vi-VN',
}) async {
  try {
    final promise = _jsSpeakText(text.toJS, speed.toJS, lang.toJS);
    if (promise == null) return false;
    final res = await promise.toDart;
    return res.toDart;
  } catch (_) {
    return false;
  }
}

Future<bool> startWebSpeechRecognition({
  required String lang,
  required void Function(String status, String? detail) onStatus,
  required void Function(List<String> candidates) onResult,
}) async {
  try {
    final statusCb = ((JSString status, JSString detail) {
      final d = detail.toDart;
      onStatus(status.toDart, d.isEmpty ? null : d);
    }).toJS;
    final resultCb = ((JSString jsonArray) {
      try {
        final decoded = jsonDecode(jsonArray.toDart);
        final list = <String>[
          if (decoded is List)
            for (final item in decoded)
              if (item is String && item.trim().isNotEmpty) item.trim(),
        ];
        onResult(list);
      } catch (_) {
        onResult(const []);
      }
    }).toJS;
    final ok = _jsStartListening(lang.toJS, statusCb, resultCb);
    return ok?.toDart ?? false;
  } catch (_) {
    return false;
  }
}

Future<void> stopWebSpeechRecognition() async {
  try {
    _jsStopListening();
  } catch (_) {}
}
