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

  group('decodeYoloEnd2End ([1, N, 6] NMS-free)', () {
    test('giải mã xyxy ngược letterbox trên ảnh không vuông 810x1080', () {
      // 810x1080 -> ratio = 640/1080 = 16/27, padLeft = 80, padTop = 0
      final lb = letterboxParams(810, 1080);
      final out = Float32List(18); // 3 rows x 6 cols
      // Hàng 0: hộp ở giữa [200, 100, 400, 500] (letterbox) -> lớp 0, score 0.92
      out[0] = 200;
      out[1] = 100;
      out[2] = 400;
      out[3] = 500;
      out[4] = 0.92;
      out[5] = 0.0;
      // Hàng 1: score thấp hơn -> lớp 5, score 0.85
      out[6] = 80;
      out[7] = 0;
      out[8] = 560;
      out[9] = 640;
      out[10] = 0.85;
      out[11] = 5.0;
      // Hàng 2: dưới ngưỡng conf -> bị lọc
      out[12] = 100;
      out[13] = 100;
      out[14] = 200;
      out[15] = 200;
      out[16] = 0.20;
      out[17] = 2.0;

      final got = decodeYoloEnd2End(
        out,
        lb: lb,
        imgW: 810,
        imgH: 1080,
        conf: 0.35,
        numClasses: 80,
      );
      expect(got.length, 2);
      expect(got[0].cocoId, 0);
      expect(got[0].conf, closeTo(0.92, 1e-6));
      expect(got[0].box.x1, closeTo((200 - 80) / lb.ratio, pxTol));
      expect(got[0].box.y1, closeTo(100 / lb.ratio, pxTol));
      expect(got[0].box.x2, closeTo((400 - 80) / lb.ratio, pxTol));
      expect(got[0].box.y2, closeTo(500 / lb.ratio, pxTol));

      expect(got[1].cocoId, 5);
      expect(got[1].box.x1, closeTo(0.0, pxTol));
      expect(got[1].box.x2, closeTo(810.0, pxTol));
      expect(got[1].box.y2, closeTo(1080.0, pxTol));
    });

    test('bỏ qua NaN, classId ngoài biên, hộp thoái hóa và lọc cross-class overlap', () {
      final lb = letterboxParams(640, 640);
      final out = Float32List(6 * 6);
      void setRow(int i, List<double> row) {
        for (var j = 0; j < 6; j++) {
          out[i * 6 + j] = row[j];
        }
      }

      // 0: NaN score -> bỏ
      setRow(0, [10, 10, 100, 100, double.nan, 0]);
      // 1: classId >= numClasses -> bỏ
      setRow(1, [10, 10, 100, 100, 0.9, 80]);
      // 2: classId < 0 -> bỏ
      setRow(2, [10, 10, 100, 100, 0.9, -1]);
      // 3: hộp thoái hóa x2 <= x1 -> bỏ
      setRow(3, [120, 10, 100, 100, 0.9, 1]);
      // 4 & 5: hai lớp khác nhau trùng khít vị trí -> giữ lớp score cao hơn
      setRow(4, [100, 100, 200, 300, 0.65, 2]);
      setRow(5, [102, 102, 198, 298, 0.88, 7]);

      final got = decodeYoloEnd2End(
        out,
        lb: lb,
        imgW: 640,
        imgH: 640,
        conf: 0.35,
        crossClassIouThr: 0.65,
        numClasses: 80,
      );
      expect(got.length, 1);
      expect(got.single.cocoId, 7);
      expect(got.single.conf, closeTo(0.88, 1e-6));
    });

    test('tôn trọng maxDet và sắp xếp giảm dần theo conf', () {
      final lb = letterboxParams(640, 640);
      final out = Float32List(4 * 6);
      final scores = [0.40, 0.95, 0.60, 0.80];
      for (var i = 0; i < 4; i++) {
        out[i * 6 + 0] = i * 50.0;
        out[i * 6 + 1] = 10.0;
        out[i * 6 + 2] = i * 50.0 + 40.0;
        out[i * 6 + 3] = 90.0;
        out[i * 6 + 4] = scores[i];
        out[i * 6 + 5] = 0.0;
      }
      final got = decodeYoloEnd2End(
        out,
        lb: lb,
        imgW: 640,
        imgH: 640,
        conf: 0.35,
        maxDet: 2,
        numClasses: 80,
      );
      expect(got.length, 2);
      expect(got[0].conf, closeTo(0.95, 1e-6));
      expect(got[1].conf, closeTo(0.80, 1e-6));
    });
  });
}
