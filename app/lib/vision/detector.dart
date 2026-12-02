/// Chạy YOLO trên máy bằng flutter_onnxruntime (CPU).
///
/// Không có backend, không có mạng: model nằm trong asset, plugin tự giải nén
/// ra thư mục tạm khi mở session. Hỗ trợ cả đầu ra End-to-End NMS-free `[1, N, 6]`
/// của YOLO26 lẫn đầu ra raw `[1, 4+C, 8400]` của YOLOv8.
library;

import 'dart:typed_data';

import 'package:flutter/foundation.dart'
    show TargetPlatform, debugPrint, defaultTargetPlatform, kIsWeb;
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_onnxruntime/flutter_onnxruntime.dart';

import '../engine/detection.dart';
import 'low_light.dart';
import 'postprocess.dart';
import 'preprocess.dart';

/// Asset model YOLO mặc định (YOLO26m COCO 80 lớp), bản mở rộng (YOLO26s Objects365 365 lớp),
/// và bản fine-tune đường phố Việt Nam (YOLO26m-VN 86 lớp).
const String kYoloCocoAssetKey = 'assets/models/yolo26m.onnx';
const String kYoloO365AssetKey = 'assets/models/yolo26s_o365.onnx';
const String kYoloVnStreetAssetKey = 'assets/models/yolo26m_vn.onnx';
const String kYoloAssetKey = kYoloCocoAssetKey;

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
    this.frameLuma = 128.0,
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
  final double frameLuma;

  int get totalMs => preprocessMs + inferenceMs + decodeMs;
}

class YoloDetector {
  YoloDetector._({
    required OrtSession session,
    required String inputName,
    required String outputName,
    required int numClasses,
    required this.activeProvider,
  }) : _session = session,
       _inputName = inputName,
       _outputName = outputName,
       _numClasses = numClasses,
       _buf = TensorBuffer();

  final OrtSession _session;
  final String _inputName;
  final String _outputName;
  final int _numClasses;
  final TensorBuffer _buf;

  /// Execution provider đang chạy thực tế (`XNNPACK`, `NNAPI`, hoặc `CPU`).
  final String activeProvider;

  int get numClasses => _numClasses;

  bool _disposed = false;

  static Future<List<OrtProvider>> _pickPreferredProviders(OnnxRuntime ort) async {
    var availableUpper = <String>{};
    try {
      final raw = await ort.getAvailableProviders();
      availableUpper = raw.map((e) => e.name.toUpperCase()).toSet();
    } catch (_) {}

    bool has(String needle) =>
        availableUpper.isEmpty || availableUpper.any((p) => p.contains(needle));

    final chosen = <OrtProvider>[];
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      if (has('XNNPACK')) chosen.add(OrtProvider.XNNPACK);
      if (has('NNAPI')) chosen.add(OrtProvider.NNAPI);
    } else if (!kIsWeb) {
      if (has('XNNPACK')) chosen.add(OrtProvider.XNNPACK);
    }
    if (!chosen.contains(OrtProvider.CPU)) {
      chosen.add(OrtProvider.CPU);
    }
    return chosen;
  }

  /// Kiểm tra một asset ONNX có tồn tại trong bundle hay chưa mà không ném lỗi.
  static Future<bool> hasAsset(String assetKey) async {
    try {
      await rootBundle.load(assetKey);
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Nạp model. Tự động ưu tiên XNNPACK / NNAPI trên Android để tăng FPS và
  /// lùi về CPU an toàn nếu thiết bị không hỗ trợ.
  static Future<YoloDetector> load({
    String assetKey = kYoloAssetKey,
    int threads = 4,
    int? numClasses,
  }) async {
    final ort = OnnxRuntime();
    final providers = await _pickPreferredProviders(ort);
    OrtSession session;
    String activeProv;
    try {
      session = await ort.createSessionFromAsset(
        assetKey,
        options: OrtSessionOptions(
          intraOpNumThreads: threads,
          interOpNumThreads: 1,
          providers: providers,
          useArena: true,
        ),
      );
      activeProv = providers.map((p) => p.name).join(',');
    } catch (e) {
      if (providers.length == 1 && providers.first == OrtProvider.CPU) {
        rethrow;
      }
      debugPrint('YoloDetector: fallback to CPU provider ($e)');
      session = await ort.createSessionFromAsset(
        assetKey,
        options: OrtSessionOptions(
          intraOpNumThreads: threads,
          interOpNumThreads: 1,
          providers: const [OrtProvider.CPU],
          useArena: true,
        ),
      );
      activeProv = 'CPU';
    }
    if (session.inputNames.isEmpty || session.outputNames.isEmpty) {
      await session.close();
      throw StateError('model $assetKey không khai báo input/output');
    }
    final resolvedClasses = numClasses ??
        (assetKey.contains('o365')
            ? 365
            : (assetKey.contains('_vn') ? 86 : 80));
    return YoloDetector._(
      session: session,
      inputName: session.inputNames.first,
      outputName: session.outputNames.first,
      numClasses: resolvedClasses,
      activeProvider: activeProv,
    );
  }

  /// Một khung hình -> danh sách hộp triển vọng.
  ///
  /// Hộp trả về tính theo **không gian hiển thị** (đã xoay), tức đúng cái
  /// `AlertEngine.process(..., imgW, imgH)` cần để ước lượng khoảng cách và hướng.
  Future<DetectionResult> detect(
    RawFrame frame, {
    double conf = kConfThr,
    double? crossClassIouThr,
    bool Function(int classA, int classB)? canCrossSuppress,
  }) async {
    if (_disposed) throw StateError('detector đã đóng');
    final imgW = frame.displayWidth;
    final imgH = frame.displayHeight;
    final lb = letterboxParams(imgW, imgH);
    final frameLuma = estimateFrameLuma(frame);

    final tPre = Stopwatch()..start();
    fillTensor(frame: frame, lb: lb, buf: _buf, meanLuma: frameLuma);
    tPre.stop();

    final value = await OrtValue.fromList(_buf.data, [1, 3, kImgSz, kImgSz]);
    Map<String, OrtValue>? outputs;
    final Float32List data;
    final List<int> outShape;
    final bool isEnd2End;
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
      outShape = out.shape;
      tDec.start();
      final flat = await out.asFlattenedList();
      final totalElements = flat.length;
      isEnd2End = (outShape.length == 3 && outShape[2] == 6) ||
          (outShape.length == 2 && outShape[1] == 6) ||
          (outShape.isEmpty && totalElements > 0 && totalElements % 6 == 0 && totalElements % kAnchors != 0);

      if (isEnd2End) {
        detectedClasses = _numClasses;
        anchors = totalElements ~/ 6;
      } else if (totalElements % kAnchors == 0) {
        final rows = totalElements ~/ kAnchors;
        if (rows < 5) {
          throw StateError('tensor output có $rows dòng (< 5) - không hợp lệ');
        }
        detectedClasses = rows - 4;
        anchors = kAnchors;
      } else {
        throw StateError(
          'tensor output shape=$outShape len=$totalElements không khớp cấu trúc End-to-End [1,N,6] '
          'hay anchor YOLO ($kAnchors)',
        );
      }
      data = flat is Float32List ? flat : Float32List.fromList(flat.cast<num>().map((num v) => v.toDouble()).toList());
    } finally {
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

    final boxes = isEnd2End
        ? decodeYoloEnd2End(
            data,
            lb: lb,
            imgW: imgW,
            imgH: imgH,
            conf: conf,
            crossClassIouThr: crossClassIouThr,
            canCrossSuppress: canCrossSuppress,
            numClasses: detectedClasses,
          )
        : decodeYolo(
            data,
            lb: lb,
            imgW: imgW,
            imgH: imgH,
            conf: conf,
            crossClassIouThr: crossClassIouThr,
            canCrossSuppress: canCrossSuppress,
            anchors: anchors,
            numClasses: detectedClasses,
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
      numClasses: detectedClasses,
      frameLuma: frameLuma,
    );
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    await _session.close();
  }
}
