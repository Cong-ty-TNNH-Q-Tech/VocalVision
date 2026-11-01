/// Thử nhanh Piper trên máy tính, không cần dựng app Flutter.
///
/// Chạy (trong thư mục app/):
///   dart run tool/tts_probe.dart
///   dart run tool/tts_probe.dart "Dừng lại. Xe phía trước rất gần."
///
/// Ra: build_logs/tts_probe.wav + số đo thời gian khởi tạo/tổng hợp.
/// Mục đích: xác nhận asset (voice + espeak-ng-data bản cắt) nói được tiếng Việt
/// và đo độ trễ trước khi nối vào hàng đợi cảnh báo.
///
/// sherpa-onnx được ghim ở dòng 1.x: từ 2.0.0, `--vits-data-dir` (espeak-ng
/// tích hợp) bị bỏ qua và model Piper đòi phonemizer bên ngoài, tức không còn
/// chạy hoàn toàn trên thiết bị. Xem `_preloadOnnxRuntime` về chuyện ORT.
library;

import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa_onnx;
import 'package:vocal_vision/tts/wav.dart';

const String voiceDir = 'assets/tts';
const String voiceName = 'vi_VN-vais1000-medium';

const List<String> defaultSentences = [
  'Dừng lại. Xe phía trước rất gần.',
  'Cẩn thận. Vạch kẻ ngang phía trước, cách ba bước.',
  'Đã qua.',
  'Ứng dụng đang quét, hãy đi chậm.',
];

sherpa_onnx.OfflineTts createTts({int threads = 2}) {
  return sherpa_onnx.OfflineTts(
    sherpa_onnx.OfflineTtsConfig(
      model: sherpa_onnx.OfflineTtsModelConfig(
        vits: sherpa_onnx.OfflineTtsVitsModelConfig(
          model: '$voiceDir/$voiceName.onnx',
          tokens: '$voiceDir/$voiceName.tokens.txt',
          dataDir: '$voiceDir/espeak-ng-data',
        ),
        numThreads: threads,
        debug: false,
        provider: 'cpu',
      ),
    ),
  );
}

/// Nạp sẵn onnxruntime đúng bản mà sherpa-onnx cần.
///
/// Windows 11 có `C:\Windows\System32\onnxruntime.dll` bản 1.17. Khi chạy bằng
/// `dart run`, thư mục của dart.exe không có onnxruntime nên bộ nạp rơi xuống
/// System32, sherpa (biên dịch với ORT 1.28) crash ngay lúc tạo session: "The
/// requested API version [28] is not available". App Flutter không gặp vấn đề
/// này vì CMake copy onnxruntime.dll của plugin cạnh file .exe - thư mục được
/// tìm đầu tiên.
void _preloadOnnxRuntime() {
  if (!Platform.isWindows) return;
  final dir = sherpa_onnx.resolveSherpaOnnxPathSync();
  if (dir == null) {
    stdout.writeln('ort preload : bỏ qua (không định vị được gói sherpa_onnx_windows)');
    return;
  }
  final ort = File('$dir${Platform.pathSeparator}onnxruntime.dll');
  if (!ort.existsSync()) {
    stdout.writeln('ort preload : bỏ qua (không có ${ort.path})');
    return;
  }
  DynamicLibrary.open(ort.path);
  stdout.writeln('ort preload : ${ort.path}');
}

void main(List<String> args) {
  // mặc định của Dart trên Windows là codepage máy (cp1252/cp1258): pipe ra
  // file là tiếng Việt thành chữ rác, không đọc được lỗi. ÉP utf8.
  stdout.encoding = utf8;
  stderr.encoding = utf8;

  final out = File('build_logs/tts_probe.wav');
  out.parent.createSync(recursive: true);

  _preloadOnnxRuntime();
  sherpa_onnx.initBindings();
  final t0 = Stopwatch()..start();
  final tts = createTts();
  t0.stop();
  stdout.writeln('init        : ${t0.elapsedMilliseconds} ms');
  stdout.writeln('sample rate : ${tts.sampleRate} Hz');
  stdout.writeln('speakers    : ${tts.numSpeakers}');

  final sentences = args.isEmpty ? defaultSentences : [args.join(' ')];
  final all = <Float32List>[];
  for (final s in sentences) {
    final sw = Stopwatch()..start();
    final audio = tts.generate(text: s, sid: 0, speed: 1.0);
    sw.stop();
    final seconds = audio.samples.length / tts.sampleRate;
    stdout.writeln(
      '${s.padRight(46)} samples=${audio.samples.length} '
      'audio=${seconds.toStringAsFixed(2)}s synth=${sw.elapsedMilliseconds}ms '
      'rtf=${(sw.elapsedMilliseconds / 1000 / (seconds == 0 ? 1 : seconds)).toStringAsFixed(2)}',
    );
    if (audio.samples.isEmpty) {
      stderr.writeln('rỗng: model không sinh ra mẫu nào cho câu này');
      continue;
    }
    all.add(audio.samples);
  }

  if (all.isEmpty) {
    stderr.writeln('không sinh được câu nào');
    exitCode = 1;
    return;
  }
  final joined = Float32List(all.fold(0, (int a, b) => a + b.length));
  var at = 0;
  for (final part in all) {
    joined.setAll(at, part);
    at += part.length;
  }
  out.writeAsBytesSync(encodeWav16(normalize(joined), tts.sampleRate));
  stdout.writeln('wav         : ${out.path} ${out.lengthSync() ~/ 1024} KB');
  tts.free();
}
