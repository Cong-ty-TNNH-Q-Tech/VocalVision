/// Chạy YOLOv8 trên máy bằng flutter_onnxruntime (CPU).
///
/// Không có backend, không có mạng: model nằm trong asset, plugin tự giải nén
/// ra thư mục tạm khi mở session. Mỗi khung đi qua ba bước - letterbox tensor,
/// suy luận, giải mã + NMS (`postprocess.dart`, đã đối chiếu golden fixture).
library;

import 'dart:typed_data';

import 'package:flutter_onnxruntime/flutter_onnxruntime.dart';

import '../engine/detection.dart';
import 'postprocess.dart';
import 'preprocess.dart';

/// Asset model YOLO trong app.
const String kYoloAssetKey = 'assets/models/yolov8n.onnx';

class DetectionResult {
  const DetectionResult({
    required this.detections,
    required this.frameWidth,
    required this.frameHeight,
    required this.tMs,
    required this.preprocessMs,
    required this.inferenceMs,
    required this.decodeMs,
  });

  /// Hộp đã quy về pixel của ảnh gốc (`frameWidth x frameHeight`).
  final List<RawDetection> detections;
  final int frameWidth;
  final int frameHeight;
  final int tMs;
  final int preprocessMs;
  final int inferenceMs;
  final int decodeMs;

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
  Future<DetectionResult> detect(RawFrame frame, {double conf = kConfThr}) async {
    if (_disposed) throw StateError('detector đã đóng');
    final imgW = frame.displayWidth;
    final imgH = frame.displayHeight;
    final lb = letterboxParams(imgW, imgH);

    final tPre = Stopwatch()..start();
    fillTensor(frame: frame, lb: lb, buf: _buf);
    tPre.stop();

    final value = await OrtValue.fromList(_buf.data, [1, 3, kImgSz, kImgSz]);
    final tInf = Stopwatch()..start();
    final outputs = await _session.run({_inputName: value});
    tInf.stop();
    final out = outputs[_outputName];
    if (out == null) {
      await value.dispose();
      throw StateError('model không trả về output "$_outputName"');
    }

    final tDec = Stopwatch()..start();
    final flat = await out.asFlattenedList();
    await value.dispose();
    // số anchor suy từ độ dài tensor thay vì đọc metadata: xuất model có động
    // kích thước thì vẫn đúng, và sai ở đây là hỏng cả pipeline nên phải báo rõ
    if (flat.length % kRows != 0) {
      throw StateError(
        'tensor output ${flat.length} phần tử không chia hết cho $kRows dòng '
        '(4 tọa độ + 80 lớp) - model không phải YOLOv8 84x8400',
      );
    }
    final anchors = flat.length ~/ kRows;
    final data = Float32List(flat.length);
    for (var i = 0; i < flat.length; i++) {
      data[i] = (flat[i] as num).toDouble();
    }
    final boxes = decodeYolo(
      data,
      lb: lb,
      imgW: imgW,
      imgH: imgH,
      conf: conf,
      anchors: anchors,
    );
    tDec.stop();

    return DetectionResult(
      detections: boxes,
      frameWidth: imgW,
      frameHeight: imgH,
      tMs: frame.tMs,
      preprocessMs: tPre.elapsedMilliseconds,
      inferenceMs: tInf.elapsedMilliseconds,
      decodeMs: tDec.elapsedMilliseconds,
    );
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    await _session.close();
  }
}
