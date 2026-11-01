/// Kiểm chứng phần nhìn trên máy: letterbox -> giải mã tensor -> NMS.
///
/// Nguồn sự thật: `test/fixtures/golden_detector.json` (đã commit trong repo)
/// do công cụ export ONNX của oracle Python sinh ra từ onnxruntime + numpy.
/// Oracle đã gỡ khỏi cây làm việc (tag `oracle-last`); cần sinh lại golden thì
/// chạy từ `app/`: `git checkout oracle-last -- ../backend` rồi
/// `python ../backend/tools/export_onnx.py`.
/// Chạy: flutter test test/detector_test.dart
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:vocal_vision/engine/detection.dart';
import 'package:vocal_vision/engine/geometry.dart';
import 'package:vocal_vision/vision/postprocess.dart';

/// Dung sai toạ độ: fixture lưu 3 chữ số, Dart tính trên float32 nên lệch cỡ
/// 1e-4 px là bình thường; 0.01 px vẫn đủ sắc để bắt lỗi sai chỉ số tensor.
const double pxTol = 0.01;

Map<String, dynamic> _golden() {
  final file = File('test/fixtures/golden_detector.json');
  if (!file.existsSync()) {
    throw StateError(
      'thiếu ${file.path} - fixture này phải nằm trong repo; bị mất thì '
      'git checkout oracle-last -- ../backend rồi chạy '
      '"python ../backend/tools/export_onnx.py" để sinh lại',
    );
  }
  return jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
}

/// Dựng lại tensor [1,84,8400] từ các anchor thưa (>= 0.02) trong fixture.
///
/// Phần còn lại để 0: điểm 0 luôn bị ngưỡng 0.25 loại, nên kết quả giải mã không
/// đổi so với tensor gốc - kiểm chứng bằng số hộp khớp expect_boxes.
Float32List _tensorFrom(List<dynamic> anchorsRows, int anchors) {
  final out = Float32List(kRows * anchors);
  for (final raw in anchorsRows) {
    final row = raw as Map<String, dynamic>;
    final a = (row['a'] as num).toInt();
    final box = row['box'] as List;
    for (var c = 0; c < 4; c++) {
      out[c * anchors + a] = (box[c] as num).toDouble();
    }
    for (final pair in (row['top'] as List)) {
      final p = pair as List;
      out[(4 + (p[0] as num).toInt()) * anchors + a] = (p[1] as num).toDouble();
    }
  }
  return out;
}

RawDetection _det(Map<String, dynamic> j) => RawDetection(
  trackId: null,
  cocoId: (j['coco_id'] as num).toInt(),
  conf: (j['conf'] as num).toDouble(),
  box: Box(
    (j['box'] as List)[0].toDouble(),
    (j['box'] as List)[1].toDouble(),
    (j['box'] as List)[2].toDouble(),
    (j['box'] as List)[3].toDouble(),
  ),
);

void main() {
  final golden = _golden();
  final image = golden['image'] as Map<String, dynamic>;
  final lbJson = golden['letterbox'] as Map<String, dynamic>;
  final thr = golden['thresholds'] as Map<String, dynamic>;
  final imgW = (image['w'] as num).toInt();
  final imgH = (image['h'] as num).toInt();

  test('fixture mô tả đúng bố cục tensor mà Dart giả định', () {
    expect(golden['layout'], 'xywh_decoded_pixels');
    expect(golden['output_shape'], [1, kRows, kAnchors]);
    expect((thr['conf'] as num).toDouble(), kConfThr);
    expect((thr['iou'] as num).toDouble(), kIouThr);
    expect((thr['max_det'] as num).toInt(), kMaxDet);
  });

  test('letterbox Dart khớp Python ở nhiều cỡ ảnh', () {
    // [ngang, cao, dst_w, dst_h, pad_left, pad_top] - tính bằng đúng thuật toán
    // trong export_onnx.py
    const cases = <List<int>>[
      [810, 1080, 480, 640, 80, 0],
      [1920, 1080, 640, 360, 0, 140],
      [1080, 1920, 360, 640, 140, 0],
      [640, 480, 640, 480, 0, 80],
      [3024, 4032, 480, 640, 80, 0],
      [1280, 720, 640, 360, 0, 140],
      [405, 540, 480, 640, 80, 0],
    ];
    for (final c in cases) {
      final lb = letterboxParams(c[0], c[1]);
      expect(
        [lb.dstW, lb.dstH, lb.padLeft, lb.padTop],
        [c[2], c[3], c[4], c[5]],
        reason: '${c[0]}x${c[1]}',
      );
    }
    final main = letterboxParams(imgW, imgH);
    // fixture lưu ratio tròn 8 chữ số thập phân
    expect(main.ratio, closeTo((lbJson['ratio'] as num).toDouble(), 1e-8));
  });

  test('giải mã tensor + NMS khớp golden trên bus.jpg', () {
    final lb = letterboxParams(imgW, imgH);
    final got = decodeYolo(
      _tensorFrom(golden['anchors'] as List, kAnchors),
      lb: lb,
      imgW: imgW,
      imgH: imgH,
    );
    final want = golden['expect_boxes'] as List;
    expect(got.length, want.length, reason: 'số hộp khác oracle');
    for (var i = 0; i < want.length; i++) {
      final e = _det(want[i] as Map<String, dynamic>);
      final g = got[i];
      expect(g.cocoId, e.cocoId, reason: 'hộp #$i sai lớp');
      expect(g.conf, closeTo(e.conf, 1e-5), reason: 'hộp #$i sai điểm');
      expect(g.box.x1, closeTo(e.box.x1, pxTol));
      expect(g.box.y1, closeTo(e.box.y1, pxTol));
      expect(g.box.x2, closeTo(e.box.x2, pxTol));
      expect(g.box.y2, closeTo(e.box.y2, pxTol));
    }
    // hộp phải nằm trong ảnh và thứ tự giảm dần theo điểm (NMS duyệt theo score)
    for (final d in got) {
      expect(d.box.x1, inInclusiveRange(0.0, imgW.toDouble()));
      expect(d.box.y2, inInclusiveRange(0.0, imgH.toDouble()));
      expect(d.box.w, greaterThan(0));
    }
    for (var i = 1; i < got.length; i++) {
      expect(got[i].conf, lessThanOrEqualTo(got[i - 1].conf + 1e-9));
    }
  });

  test('NMS triệt tiêu trong cùng lớp, không triệt tiêu khác lớp', () {
    Box b(double x1, double y1, double x2, double y2) => Box(x1, y1, x2, y2);
    RawDetection d(int cls, double conf, Box box) =>
        RawDetection(trackId: null, cocoId: cls, conf: conf, box: box);

    final sameClass = [
      d(0, 0.9, b(0, 0, 10, 10)),
      d(0, 0.5, b(1, 0, 11, 10)), // IoU = 90/110 = 0.818 > 0.7 -> bị diệt
      d(0, 0.7, b(40, 40, 60, 60)), // xa -> sống
      d(5, 0.8, b(0, 0, 10, 10)), // khác lớp -> sống dù trùng hẳn
    ];
    final kept = nms(sameClass);
    expect([for (final k in kept) k.conf], [0.9, 0.8, 0.7]);
    expect([for (final k in kept) k.cocoId], [0, 5, 0]);

    // ngưỡng là "lớn hơn" chứ không phải "lớn hơn hoặc bằng"
    final borderline = [
      d(0, 0.9, b(0, 0, 10, 10)),
      d(0, 0.6, b(0, 0, 10, 24)), // IoU = 100/240 ≈ 0.417 < 0.7 -> sống
    ];
    expect(nms(borderline).length, 2);
    expect(nms(borderline, thr: 0.4).length, 1);
    expect(nms(sameClass, keep: 2).length, 2);
  });

  test('iou tính đúng trên hình quen thuộc', () {
    expect(iou(Box(0, 0, 10, 10), Box(0, 0, 10, 10)), closeTo(1.0, 1e-12));
    expect(iou(Box(0, 0, 10, 10), Box(20, 20, 30, 30)), 0.0);
    expect(iou(Box(0, 0, 10, 10), Box(5, 0, 15, 10)), closeTo(1 / 3, 1e-12));
    // hộp suy biến (diện tích 0) không được chia cho 0
    expect(iou(Box(0, 0, 0, 0), Box(0, 0, 5, 5)), 0.0);
    expect(iou(Box(0, 0, 0, 0), Box(0, 0, 0, 0)), 0.0);
  });

  test('anchor dưới ngưỡng bị loại ngay từ vòng đọc điểm', () {
    final out = Float32List(kRows * kAnchors);
    // một hộp lớp 2 điểm 0.24 (dưới 0.25) và một hộp lớp 7 điểm 0.25 (bằng)
    void put(int a, List<double> xywh, int cls, double score) {
      for (var c = 0; c < 4; c++) {
        out[c * kAnchors + a] = xywh[c];
      }
      out[(4 + cls) * kAnchors + a] = score;
    }

    put(10, [100, 100, 40, 40], 2, 0.24);
    put(20, [300, 300, 40, 40], 7, 0.25);
    final got = decodeYolo(
      out,
      lb: letterboxParams(640, 640),
      imgW: 640,
      imgH: 640,
    );
    expect(got.length, 1);
    expect(got.single.cocoId, 7);
  });
}
