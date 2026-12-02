/// Kết quả thô của bước nhận dạng, đưa vào AlertEngine.
///
/// Tương ứng `RawDetection` trong oracle Python.
library;

import 'geometry.dart';

class RawDetection {
  const RawDetection({
    required this.trackId,
    required this.cocoId,
    required this.conf,
    required this.box,
    this.depthMeters,
  });

  /// Id tracker xuyên khung hình; null nếu bộ nhận dạng không tracking.
  final int? trackId;
  final int cocoId;
  final double conf;
  final Box box;

  /// Khoảng cách phụ trợ (mét) suy ra từ bản đồ độ sâu (Depth Anything V2).
  final double? depthMeters;
}
