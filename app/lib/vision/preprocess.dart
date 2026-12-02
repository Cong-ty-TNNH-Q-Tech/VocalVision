/// Đưa khung hình thô về tensor `[1,3,640,640]` mà YOLOv8 ăn.
///
/// Làm thuần Dart để chạy được trong isolate nền: không đụng `dart:ui`, không
/// gọi plugin, nên pipeline camera không blocked luồng giao diện.
///
/// Thư tự đúng như ultralytics: phóng giữ tỉ lệ + padding đối xứng màu 114, rồi
/// chia 255, xếp kênh CHW. Khác với cv2 ở chỗ nội suy song tuyến tính tự viết
/// (cv2 dùng hệ số chính xác hơn một chút) - sai số chỉ ở mức làm tròn màu,
/// không đổi kết quả kiểm tra hộp vì phần giải mã được đối chiếu bằng
/// `test/fixtures/golden_detector.json` với tensor do Python tạo.
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'postprocess.dart';

/// Định dạng điểm ảnh mà nguồn khung hình giao.
enum FrameFormat {
  /// 4 byte/điểm: R, G, B, A (ảnh giải mã bằng `dart:ui` trên desktop).
  rgba8888,

  /// Y plans rồi VU xen kẽ - định dạng CameraX trả trên Android.
  nv21,
}

/// Một khung hình thô chưa xử lý.
class RawFrame {
  const RawFrame({
    required this.pixels,
    required this.width,
    required this.height,
    required this.format,
    this.rotation = 0,
    this.tMs = 0,
  });

  final Uint8List pixels;

  /// Kích thước **đệm** theo trục của cảm biến, không phải hướng cầm máy.
  final int width;
  final int height;
  final FrameFormat format;

  /// Góc xoay theo chiều kim đồng hồ để ảnh đúng hướng khi hiển thị: 0/90/180/270.
  /// CameraX trả đệm nằm ngang trong khi điện thoại cầm đứng -> phải xoay 90.
  final int rotation;

  /// Mốc thời gian của khung (ms) - Engine dùng để tính tốc độ đóng khoảng cách.
  final int tMs;

  int get byteLength => pixels.length;

  /// Số byte **tối thiểu** đệm ảnh phải có để đọc được toàn khung theo [format].
  ///
  /// NV21 lưu Y cho hết khung rồi tới một plane UV bằng nửa số điểm ảnh, nên
  /// `w*h*3/2`; RGBA8888 là `w*h*4`. Đếm đủ chứ không đoán: phần giải mã ảnh
  /// (`ReplayFrameSource`) và CameraX đều có thể trả đệm bị cắt khi tiến trình
  /// bị áp lực bộ nhớ, và đọc quá cuối đệm là `RangeError` giữa vòng lặp 409k
  /// điểm ảnh.
  int get minimumByteLength =>
      format == FrameFormat.rgba8888 ? width * height * 4 : (width * height * 3) ~/ 2;

  /// Khung này có an toàn để lấy điểm ảnh không?
  ///
  /// `false` khi kích thước thoái hóa (0) HOẶC đệm ngắn hơn khai báo. Đây là cửa
  /// duy nhất mà mọi nguồn khung phải đi qua: xem `fillTensor`.
  bool get isUsable => width > 0 && height > 0 && pixels.length >= minimumByteLength;

  /// Bề ngang sau khi xoay - không gian mà geometry/risk làm việc.
  int get displayWidth => rotated ? height : width;
  int get displayHeight => rotated ? width : height;
  bool get rotated => rotation == 90 || rotation == 270;
}

/// Số phần tử tensor: 3 kênh * 640 * 640.
int get tensorElements => 3 * kImgSz * kImgSz;

/// Bộ đệm tensor tái sử dụng - tránh cấp phát 4.9 MB mỗi khung.
class TensorBuffer {
  TensorBuffer({this.size = kImgSz}) : data = Float32List(3 * size * size) {
    data.fillRange(0, data.length, kPadValue / 255.0);
  }

  final Float32List data;
  final int size;

  /// Letterbox đã áp lên đệm này. Vùng pad không bao giờ đổi nên chỉ cần tô lại
  /// khi khung hình đổi kích thước - tiết kiệm 1.2 triệu phép ghi mỗi khung.
  Letterbox? applied;
}

/// Bảng tra tăng sáng vùng tối (Gamma = 0.65) cho ảnh ban đêm (`meanLuma < 55`).
final Float32List _lowLightGammaLut = (() {
  final lut = Float32List(256);
  for (var i = 0; i < 256; i++) {
    lut[i] = math.pow(i / 255.0, 0.65).toDouble();
  }
  return lut;
})();

double _clamp(double v, double max) => v < 0 ? 0 : (v > max ? max : v);

int _clampByte(double v) {
  if (v <= 0) return 0;
  if (v >= 255) return 255;
  return v.round();
}


/// Tô pad 114/255 toàn bộ tensor trước khi dán ảnh vào.
void _repad(Float32List dst) => dst.fillRange(0, dst.length, kPadValue / 255.0);

/// Đọc RGB (0..255) tại tọa độ ảnh gốc, đã nội suy song tuyến tính.
void _sampleRgba(RawFrame f, double sx, double sy, Float64List rgb) {
  final x0 = sx.floor();
  final y0 = sy.floor();
  final x1 = x0 + 1 < f.width ? x0 + 1 : x0;
  final y1 = y0 + 1 < f.height ? y0 + 1 : y0;
  final wx = sx - x0;
  final wy = sy - y0;

  final i00 = (y0 * f.width + x0) * 4;
  final i10 = (y0 * f.width + x1) * 4;
  final i01 = (y1 * f.width + x0) * 4;
  final i11 = (y1 * f.width + x1) * 4;
  final p = f.pixels;

  for (var c = 0; c < 3; c++) {
    final a = p[i00 + c] * (1 - wx) + p[i10 + c] * wx;
    final b = p[i01 + c] * (1 - wx) + p[i11 + c] * wx;
    rgb[c] = a * (1 - wy) + b * wy;
  }
}

/// BT.601: Y'CbCr -> R'G'B'. CameraX không cho RGB trực tiếp nên phải tự đổi.
void _sampleNv21(RawFrame f, double sx, double sy, Float64List rgb) {
  final x0 = sx.floor();
  final y0 = sy.floor();
  final x1 = x0 + 1 < f.width ? x0 + 1 : x0;
  final y1 = y0 + 1 < f.height ? y0 + 1 : y0;
  final wx = sx - x0;
  final wy = sy - y0;
  final wx1 = 1.0 - wx;
  final wy1 = 1.0 - wy;
  final w00 = wx1 * wy1;
  final w10 = wx * wy1;
  final w01 = wx1 * wy;
  final w11 = wx * wy;

  final w = f.width;
  final plane = f.height * w;
  final p = f.pixels;

  final rowY0 = y0 * w;
  final rowY1 = y1 * w;
  final y = p[rowY0 + x0] * w00 +
      p[rowY0 + x1] * w10 +
      p[rowY1 + x0] * w01 +
      p[rowY1 + x1] * w11;

  final uvRow0 = plane + (y0 >> 1) * w;
  final uvRow1 = plane + (y1 >> 1) * w;
  final uvCol0 = x0 & ~1;
  final uvCol1 = x1 & ~1;
  final at00 = uvRow0 + uvCol0;
  final at10 = uvRow0 + uvCol1;
  final at01 = uvRow1 + uvCol0;
  final at11 = uvRow1 + uvCol1;

  final vv = p[at00] * w00 +
      p[at10] * w10 +
      p[at01] * w01 +
      p[at11] * w11;
  final uu = p[at00 + 1] * w00 +
      p[at10 + 1] * w10 +
      p[at01 + 1] * w01 +
      p[at11 + 1] * w11;

  final cb = uu - 128.0;
  final cr = vv - 128.0;
  rgb[0] = _clamp(y + 1.402 * cr, 255.0);
  rgb[1] = _clamp(y - 0.714136 * cr - 0.344136 * cb, 255.0);
  rgb[2] = _clamp(y + 1.772 * cb, 255.0);
}

/// Đọc RGB (0..255) tại một điểm theo **tọa độ hiển thị** (đã xoay, gốc trên-trái).
///
/// Dùng cho phân tích cảnh phố (màu đèn giao thông, vạch qua đường) - cùng hệ
/// tọa độ với hộp YOLO, không phải hệ của đệm cảm biến. Khung hỏng cho màu đen.
void sampleDisplayPixel(RawFrame f, double dx, double dy, Float64List rgb) {
  if (!f.isUsable) {
    rgb[0] = 0;
    rgb[1] = 0;
    rgb[2] = 0;
    return;
  }
  final bw = f.width;
  final bh = f.height;
  double sx, sy;
  switch (f.rotation) {
    case 90:
      sx = dy;
      sy = bh - dx;
    case 180:
      sx = bw - dx;
      sy = bh - dy;
    case 270:
      sx = bw - dy;
      sy = dx;
    default:
      sx = dx;
      sy = dy;
  }
  final clampedX = _clamp(sx - 0.5, (bw - 1).toDouble());
  final clampedY = _clamp(sy - 0.5, (bh - 1).toDouble());
  if (f.format == FrameFormat.rgba8888) {
    _sampleRgba(f, clampedX, clampedY, rgb);
  } else {
    _sampleNv21(f, clampedX, clampedY, rgb);
  }
}

/// Dán [frame] vào tensor letterbox [buf]. Trả về cùng uf cho gọn.
///
/// dstW/dstH lấy từ [lb] - vùng ảnh thật trong canvas vuông, phần còn lại là
/// pad 114. Ảnh nhỏ hơn 640 thì phóng lên, lớn thì thu xuống; không bao giờ kéo
/// lệch tỉ lệ vì méo hình làm sai chiều cao hộp -> sai khoảng cách ước lượng.
Float32List fillTensor({
  required RawFrame frame,
  required Letterbox lb,
  required TensorBuffer buf,
  double? meanLuma,
}) {
  final size = buf.size;
  final dst = buf.data;

  // Khung hỏng -> trả về tensor toàn màu pad 114 (model sẽ không thấy gì), tức
  // đường đi an toàn nhất, không phải RangeError hay NaN giữa chót suy luận.
  if (!frame.isUsable) {
    _repad(dst);
    buf.applied = null;
    return dst;
  }

  final bw = frame.width; // đệm theo trục cảm biến
  final bh = frame.height;
  final dw = frame.displayWidth; // không gian hiển thị sau khi xoay
  final dh = frame.displayHeight;

  final sxScale = lb.dstW == 0 ? 1.0 : dw / lb.dstW;
  final syScale = lb.dstH == 0 ? 1.0 : dh / lb.dstH;

  if (buf.applied == null ||
      buf.applied!.padLeft != lb.padLeft ||
      buf.applied!.padTop != lb.padTop ||
      buf.applied!.dstW != lb.dstW ||
      buf.applied!.dstH != lb.dstH) {
    _repad(dst);
    buf.applied = lb;
  }

  final maxBx = (bw - 1).toDouble();
  final maxBy = (bh - 1).toDouble();
  final plane = size * size;
  final p = frame.pixels;
  final rot = frame.rotation;
  const kInv255 = 1.0 / 255.0;
  final boostLowLight = meanLuma != null && meanLuma < 55.0;
  final double gammaBlend = boostLowLight
      ? ((55.0 - meanLuma) / 30.0).clamp(0.0, 1.0)
      : 0.0;
  final double linearBlend = 1.0 - gammaBlend;

  // Nhánh chuyên biệt theo định dạng và góc xoay để triệt tiêu toàn bộ closure
  // dispatch và branch predictor overhead trong vòng lặp 307.200 điểm ảnh.
  if (frame.format == FrameFormat.nv21) {
    final uvPlane = bh * bw;
    for (var dy = lb.padTop; dy < lb.padTop + lb.dstH && dy < size; dy++) {
      final yc = (dy - lb.padTop + 0.5) * syScale;
      final rowAt = dy * size;
      for (var dx = lb.padLeft; dx < lb.padLeft + lb.dstW && dx < size; dx++) {
        final xc = (dx - lb.padLeft + 0.5) * sxScale;
        double sx, sy;
        if (rot == 90) {
          sx = yc;
          sy = bh - xc;
        } else if (rot == 0) {
          sx = xc;
          sy = yc;
        } else if (rot == 180) {
          sx = bw - xc;
          sy = bh - yc;
        } else {
          sx = bw - yc;
          sy = xc;
        }
        sx = _clamp(sx - 0.5, maxBx);
        sy = _clamp(sy - 0.5, maxBy);

        final x0 = sx.floor();
        final y0 = sy.floor();
        final x1 = x0 + 1 < bw ? x0 + 1 : x0;
        final y1 = y0 + 1 < bh ? y0 + 1 : y0;
        final wx = sx - x0;
        final wy = sy - y0;
        final wx1 = 1.0 - wx;
        final wy1 = 1.0 - wy;
        final w00 = wx1 * wy1;
        final w10 = wx * wy1;
        final w01 = wx1 * wy;
        final w11 = wx * wy;

        final rowY0 = y0 * bw;
        final rowY1 = y1 * bw;
        final yVal = p[rowY0 + x0] * w00 +
            p[rowY0 + x1] * w10 +
            p[rowY1 + x0] * w01 +
            p[rowY1 + x1] * w11;

        final uvRow0 = uvPlane + (y0 >> 1) * bw;
        final uvRow1 = uvPlane + (y1 >> 1) * bw;
        final uvCol0 = x0 & ~1;
        final uvCol1 = x1 & ~1;
        final at00 = uvRow0 + uvCol0;
        final at10 = uvRow0 + uvCol1;
        final at01 = uvRow1 + uvCol0;
        final at11 = uvRow1 + uvCol1;

        final vVal = p[at00] * w00 +
            p[at10] * w10 +
            p[at01] * w01 +
            p[at11] * w11;
        final uVal = p[at00 + 1] * w00 +
            p[at10 + 1] * w10 +
            p[at01 + 1] * w01 +
            p[at11 + 1] * w11;

        final cb = uVal - 128.0;
        final cr = vVal - 128.0;
        final rRaw = _clamp(yVal + 1.402 * cr, 255.0);
        final gRaw = _clamp(yVal - 0.714136 * cr - 0.344136 * cb, 255.0);
        final bRaw = _clamp(yVal + 1.772 * cb, 255.0);
        final at = rowAt + dx;
        if (!boostLowLight) {
          dst[at] = rRaw * kInv255;
          dst[plane + at] = gRaw * kInv255;
          dst[2 * plane + at] = bRaw * kInv255;
        } else {
          final rIdx = _clampByte(rRaw);
          final gIdx = _clampByte(gRaw);
          final bIdx = _clampByte(bRaw);
          dst[at] = linearBlend * (rRaw * kInv255) + gammaBlend * _lowLightGammaLut[rIdx];
          dst[plane + at] = linearBlend * (gRaw * kInv255) + gammaBlend * _lowLightGammaLut[gIdx];
          dst[2 * plane + at] = linearBlend * (bRaw * kInv255) + gammaBlend * _lowLightGammaLut[bIdx];
        }
      }
    }
  } else {
    // RGBA8888 fallback cho chế độ phát lại / desktop
    final rgb = Float64List(3);
    for (var dy = lb.padTop; dy < lb.padTop + lb.dstH && dy < size; dy++) {
      final yc = (dy - lb.padTop + 0.5) * syScale;
      final rowAt = dy * size;
      for (var dx = lb.padLeft; dx < lb.padLeft + lb.dstW && dx < size; dx++) {
        final xc = (dx - lb.padLeft + 0.5) * sxScale;
        double sx, sy;
        if (rot == 90) {
          sx = yc;
          sy = bh - xc;
        } else if (rot == 0) {
          sx = xc;
          sy = yc;
        } else if (rot == 180) {
          sx = bw - xc;
          sy = bh - yc;
        } else {
          sx = bw - yc;
          sy = xc;
        }
        sx = _clamp(sx - 0.5, maxBx);
        sy = _clamp(sy - 0.5, maxBy);
        _sampleRgba(frame, sx, sy, rgb);
        final at = rowAt + dx;
        if (!boostLowLight) {
          dst[at] = rgb[0] * kInv255;
          dst[plane + at] = rgb[1] * kInv255;
          dst[2 * plane + at] = rgb[2] * kInv255;
        } else {
          final rIdx = _clampByte(rgb[0]);
          final gIdx = _clampByte(rgb[1]);
          final bIdx = _clampByte(rgb[2]);
          dst[at] = linearBlend * (rgb[0] * kInv255) + gammaBlend * _lowLightGammaLut[rIdx];
          dst[plane + at] = linearBlend * (rgb[1] * kInv255) + gammaBlend * _lowLightGammaLut[gIdx];
          dst[2 * plane + at] = linearBlend * (rgb[2] * kInv255) + gammaBlend * _lowLightGammaLut[bIdx];
        }
      }
    }
  }
  return dst;
}

/// Convenience: letterbox + tensor trong một lời gọi (mỗi lần cấp phát mới).
TensorBuffer tensorFromFrame(RawFrame frame, {int size = kImgSz}) {
  final buf = TensorBuffer(size: size);
  fillTensor(
    frame: frame,
    lb: letterboxParams(frame.displayWidth, frame.displayHeight, size: size),
    buf: buf,
  );
  return buf;
}
