/// Stub không làm gì trên Android/Windows/Test (dùng native AudioPlayer & MethodChannel).
library;

import 'dart:typed_data';

Future<bool> playWebWav(Uint8List wav, double seconds) async => false;

Future<void> stopWebAudio() async {}

Future<bool> speakWebText(
  String text, {
  double speed = 1.0,
  String lang = 'vi-VN',
}) async => false;

Future<bool> startWebSpeechRecognition({
  required String lang,
  required void Function(String status, String? detail) onStatus,
  required void Function(List<String> candidates) onResult,
}) async => false;

Future<void> stopWebSpeechRecognition() async {}
