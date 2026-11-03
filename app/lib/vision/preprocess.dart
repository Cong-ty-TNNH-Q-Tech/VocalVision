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

double _clamp(double v, double max) => v < 0 ? 0 : (v > max ? max : v);

/// Bộ hai hàm biến đổi tọa độ hiển thị (liên tục, gốc trên-trái) -> tọa độ đệm.
///
/// Quy ước: xoay ảnh `rotation` độ theo chiều kim đồng hồ để có hướng hiển thị.
/// Với đệm WxH, điểm hiển thị (X, Y) tương ứng:
///   0   -> (X, Y)
///   90  -> (Y, H - X)      (góc trên-trái cảm biến rơi vào cạnh trên-bên phải)
///   180 -> (W - X, H - Y)
///   270 -> (W - Y, X)
/// Trả về hàm thay vì tính trong vòng lặp: khỏi cấp phát một object cho mỗi
/// điểm ảnh (409k điểm mỗi khung) và khỏi nhánh hóa ở mỗi vòng.
({double Function(double x, double y) x, double Function(double x, double y) y})
    rotationMapper(int rotation, int w, int h) {
  switch (rotation) {
    case 90:
      return (x: (X, Y) => Y, y: (X, Y) => h - X);
    case 180:
      return (x: (X, Y) => w - X, y: (X, Y) => h - Y);
    case 270:
      return (x: (X, Y) => w - Y, y: (X, Y) => X);
    default:
      return (x: (X, Y) => X, y: (X, Y) => Y);
  }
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

  final w = f.width;
  final plane = f.height * w;
  final p = f.pixels;

  double luma(int x, int y) => p[y * w + x].toDouble();
  // sắc độ: hai dòng chẵn mới có một dòng VU, mỗi 2 điểm ảnh một cặp; NV21 đặt V trước U
  double chroma(int x, int y, {required bool v}) {
    final row = (y >> 1) * w;
    final col = x & ~1;
    final at = plane + row + col;
    return (v ? p[at] : p[at + 1]).toDouble();
  }

  final y = luma(x0, y0) * (1 - wx) * (1 - wy) +
      luma(x1, y0) * wx * (1 - wy) +
      luma(x0, y1) * (1 - wx) * wy +
      luma(x1, y1) * wx * wy;
  final vv = chroma(x0, y0, v: true) * (1 - wx) * (1 - wy) +
      chroma(x1, y0, v: true) * wx * (1 - wy) +
      chroma(x0, y1, v: true) * (1 - wx) * wy +
      chroma(x1, y1, v: true) * wx * wy;
  final uu = chroma(x0, y0, v: false) * (1 - wx) * (1 - wy) +
      chroma(x1, y0, v: false) * wx * (1 - wy) +
      chroma(x0, y1, v: false) * (1 - wx) * wy +
      chroma(x1, y1, v: false) * wx * wy;

  final cb = uu - 128.0;
  final cr = vv - 128.0;
  rgb[0] = _clamp(y + 1.3707 * cr, 255.0);
  rgb[1] = _clamp(y - 0.698 * cr - 0.339 * cb, 255.0);
  rgb[2] = _clamp(y + 1.732 * cb, 255.0);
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
  final map = rotationMapper(f.rotation, f.width, f.height);
  final sx = _clamp(map.x(dx, dy) - 0.5, (f.width - 1).toDouble());
  final sy = _clamp(map.y(dx, dy) - 0.5, (f.height - 1).toDouble());
  if (f.format == FrameFormat.rgba8888) {
    _sampleRgba(f, sx, sy, rgb);
  } else {
    _sampleNv21(f, sx, sy, rgb);
  }
}

/// Dán [frame] vào tensor letterbox [buf]. Trả về cùng `buf` cho gọn.
///
/// `dstW/dstH` lấy từ [lb] - vùng ảnh thật trong canvas vuông, phần còn lại là
/// pad 114. Ảnh nhỏ hơn 640 thì phóng lên, lớn thì thu xuống; không bao giờ kéo
/// lệch tỉ lệ vì méo hình làm sai chiều cao hộp -> sai khoảng cách ước lượng.
Float32List fillTensor({
  required RawFrame frame,
  required Letterbox lb,
  required TensorBuffer buf,
}) {
  final size = buf.size;
  final dst = buf.data;

  // Khung hỏng -> trả về tensor toàn màu pad 114 (model sẽ không thấy gì), tức
  // đường đi an toàn nhất, không phải RangeError hay NaN giữa chót suy luận. Lý
  // do đặt ở đây: `GuardController._process` bắt mọi exception và gọi
  // `_failAndSay` - một khung hình hỏng sẽ **dừng cả ca trực** và nói "Lỗi xử lý
  // khung hình". Với người mù đang đi đường, thiết bị nghỉ giữa chừng nguy hiểm
  // gần bằng nó im lặng.
  //
  // `buf.applied = null` buộc lần kế tiếp phải tô lại pad: nếu chỉ return mà giữ
  // `applied` thì tensor còn mang ảnh của khung tốt trước đó, và app sẽ đọc lại
  // cảnh báo của một vật cản đã không còn trước mặt - tệ hơn cả im lặng.
  if (!frame.isUsable) {
    _repad(dst);
    buf.applied = null;
    return dst;
  }

  final bw = frame.width; // đệm theo trục cảm biến
  final bh = frame.height;
  final dw = frame.displayWidth; // không gian hiển thị sau khi xoay
  final dh = frame.displayHeight;

  final rgb = Float64List(3);
  final map = rotationMapper(frame.rotation, bw, bh);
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
  for (var dy = lb.padTop; dy < lb.padTop + lb.dstH && dy < size; dy++) {
    // quy chiếu dòng một lần, khỏi nhân lại cho từng cột
    final yc = (dy - lb.padTop + 0.5) * syScale; // tâm điểm ảnh, không gian hiển thị
    for (var dx = lb.padLeft; dx < lb.padLeft + lb.dstW && dx < size; dx++) {
      final xc = (dx - lb.padLeft + 0.5) * sxScale;
      // phải xoay xong mới trừ 0.5: phép lật trục đổi dấu hiệu chỉnh này
      final sx = _clamp(map.x(xc, yc) - 0.5, maxBx);
      final sy = _clamp(map.y(xc, yc) - 0.5, maxBy);
      if (frame.format == FrameFormat.rgba8888) {
        _sampleRgba(frame, sx, sy, rgb);
      } else {
        _sampleNv21(frame, sx, sy, rgb);
      }
      final at = dy * size + dx;
      dst[at] = rgb[0] / 255.0;
      dst[plane + at] = rgb[1] / 255.0;
      dst[2 * plane + at] = rgb[2] / 255.0;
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
