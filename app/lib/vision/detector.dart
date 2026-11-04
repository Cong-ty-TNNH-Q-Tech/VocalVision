/// Chạy YOLOv8 trên máy bằng flutter_onnxruntime (CPU).
///
/// Không có backend, không có mạng: model nằm trong asset, plugin tự giải nén
/// ra thư mục tạm khi mở session. Mỗi khung đi qua ba bước - letterbox tensor,
/// suy luận, giải mã + NMS (`postprocess.dart`, đã đối chiếu golden fixture).
library;

import 'dart:typed_data';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_onnxruntime/flutter_onnxruntime.dart';

import '../engine/detection.dart';
import 'postprocess.dart';
import 'preprocess.dart';

/// Asset model YOLO mặc định (Objects365 365 lớp) và bản COCO (80 lớp).
const String kYoloAssetKey = 'assets/models/yolov8_o365.onnx';
const String kYoloCocoAssetKey = 'assets/models/yolov8n.onnx';

class DetectionResult {
  const DetectionResult({
    required this.detections,
    required this.frameWidth,
    required this.frameHeight,
    required this.tMs,
    required this.preprocessMs,
    required this.inferenceMs,
    required this.decodeMs,
    this.numClasses = 80,
  });

  /// Hộp đã quy về pixel của ảnh gốc (`frameWidth x frameHeight`).
  final List<RawDetection> detections;
  final int frameWidth;
  final int frameHeight;
  final int tMs;
  final int preprocessMs;
  final int inferenceMs;
  final int decodeMs;
  final int numClasses;

  int get totalMs => preprocessMs + inferenceMs + decodeMs;
}

class YoloDetector {
  YoloDetector._({
    required OrtSession session,
    required String inputName,
    required String outputName,
  }) : _session = session,
       _inputName = inputName,
       _outputName = outputName,
       _buf = TensorBuffer();

  final OrtSession _session;
  final String _inputName;
  final String _outputName;
  final TensorBuffer _buf;

  bool _disposed = false;

  /// Nạp model. `threads` nên để 2-4: YOLOv8n trên CPU điện thoại ăn gần hết một
  /// nhân, để slack cho camera và TTS.
  static Future<YoloDetector> load({
    String assetKey = kYoloAssetKey,
    int threads = 2,
  }) async {
    final ort = OnnxRuntime();
    final session = await ort.createSessionFromAsset(
      assetKey,
      options: OrtSessionOptions(
        intraOpNumThreads: threads,
        interOpNumThreads: 1,
      ),
    );
    if (session.inputNames.isEmpty || session.outputNames.isEmpty) {
      await session.close();
      throw StateError('model $assetKey không khai báo input/output');
    }
    return YoloDetector._(
      session: session,
      inputName: session.inputNames.first,
      outputName: session.outputNames.first,
    );
  }

  /// Một khung hình -> danh sách hộp triển vọng đã qua NMS.
  ///
  /// Hộp trả về tính theo **không gian hiển thị** (đã xoay), tức đúng cái
  /// `AlertEngine.process(..., imgW, imgH)` cần để ước lượng khoảng cách và hướng.
  Future<DetectionResult> detect(RawFrame frame, {double conf = kConfThr, double? crossClassIouThr}) async {
    if (_disposed) throw StateError('detector đã đóng');
    final imgW = frame.displayWidth;
    final imgH = frame.displayHeight;
    final lb = letterboxParams(imgW, imgH);

    final tPre = Stopwatch()..start();
    fillTensor(frame: frame, lb: lb, buf: _buf);
    tPre.stop();

    final value = await OrtValue.fromList(_buf.data, [1, 3, kImgSz, kImgSz]);
    // flutter_onnxruntime là plugin method-channel: phía Android giữ MỌI tensor
    // trong một map (`ortValues[valueId]`) và chỉ gỡ khi Dart gọi releaseOrtValue.
    // Output YOLO [1,84,8400] ~2.8 MB native cho mỗi khung: quên dispose là rò
    // ~42 MB/giây lúc 15 fps, Android diệt app giữa đường đi - mà người mù không
    // hiểu vì sao thiết bị bỗng câm. Vì vậy mọi lối ra đều phải qua `finally`.
    Map<String, OrtValue>? outputs;
    final Float32List data;
    final int anchors;
    final int detectedClasses;
    final Stopwatch tInf = Stopwatch();
    final Stopwatch tDec = Stopwatch();
    try {
      tInf.start();
      outputs = await _session.run({_inputName: value});
      tInf.stop();
      final out = outputs[_outputName];
      if (out == null) {
        throw StateError('model không trả về output "$_outputName"');
      }
      // Bắt đầu đo tDec TRƯỚC asFlattenedList để tính cả thời gian truyền IPC 2.8 MB từ native sang Dart
      tDec.start();
      final flat = await out.asFlattenedList();
      // số anchor suy từ độ dài tensor thay vì đọc metadata: hỗ trợ linh hoạt
      // cả COCO (84x8400) lẫn Objects365 (369x8400)
      final totalElements = flat.length;
      if (totalElements % kAnchors != 0) {
        throw StateError(
          'tensor output $totalElements phần tử không chia hết cho $kAnchors anchor '
          '- model không tương thích cấu trúc anchor YOLO',
        );
      }
      final rows = totalElements ~/ kAnchors;
      if (rows < 5) {
        throw StateError('tensor output có $rows dòng (< 5) - không hợp lệ');
      }
      detectedClasses = rows - 4;
      anchors = kAnchors;
      // Plugin gửi FloatArray nên Dart nhận được Float32List sẵn (StandardMessageCodec);
      // vòng lặp copy từng phần tử 700k lần mỗi khung là mất phí thật, chỉ giữ
      // đường copy làm fallback cho nền tảng trả List<dynamic>.
      data = flat is Float32List ? flat : Float32List.fromList(flat.cast<num>().map((num v) => v.toDouble()).toList());
    } finally {
      // Hai bước dispose ĐỘC LẬP với nhau. Để `await value.dispose()` trần trụi ở
      // dòng đầu nghĩa là nếu nó ném lỗi thì vòng for bên dưới KHÔNG chạy - mất
      // luôn cả output 2.8 MB native, tức đúng cái rò mà khối finally này sinh ra
      // để chặn. Lỗi dispose cũng không được đè lên lỗi suy luận (thứ người dùng
      // cần nghe), nên chỉ ghi ra log.
      try {
        await value.dispose();
      } catch (e) {
        debugPrint('dispose tensor đầu vào: $e');
      }
      for (final o in outputs?.values ?? const <OrtValue>[]) {
        try {
          await o.dispose();
        } catch (e) {
          debugPrint('dispose tensor output: $e');
        }
      }
    }

    final boxes = decodeYolo(
      data,
      lb: lb,
      imgW: imgW,
      imgH: imgH,
      conf: conf,
      crossClassIouThr: crossClassIouThr,
      anchors: anchors,
      numClasses: detectedClasses,
    );
    // Đồng hồ giải mã dừng ở ĐÂY chứ không sau `asFlattenedList`: decodeYolo + NMS
    // là vòng lặp 8400 anchor trên luồng giao diện, thường tốn hơn cả suy luận.
    // Ngừng đo sớm thì `totalMs` báo thấp hơn thời gian thật, và `healthLine()`
    // nói với người dùng rằng app nhanh hơn cái nó đang chạy.
    tDec.stop();

    return DetectionResult(
      detections: boxes,
      frameWidth: imgW,
      frameHeight: imgH,
      tMs: frame.tMs,
      preprocessMs: tPre.elapsedMilliseconds,
      inferenceMs: tInf.elapsedMilliseconds,
      decodeMs: tDec.elapsedMilliseconds,
      numClasses: detectedClasses,
    );
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    await _session.close();
  }
}
