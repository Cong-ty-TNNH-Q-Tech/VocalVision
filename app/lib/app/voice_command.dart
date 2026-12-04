/// Điều khiển bằng Giọng nói Offline & Phím cứng Âm lượng / Tai nghe.
///
/// Thiết kế cho người khiếm thị:
///  * **Phím cứng Âm lượng (Hardware Volume Keys)**: không cần nhìn màn hình,
///    bấm đúp Tăng âm lượng để Bắt đầu canh đường (hoặc hỏi "Trước mặt có gì"
///    khi đang quét), bấm đúp Giảm âm lượng hoặc nút giữa tai nghe để mở
///    Micro ra lệnh giọng nói (hoặc Bật/Tắt tiếng nếu máy không có mic).
///  * **Bộ khớp lệnh giọng nói tiếng Việt (`VoiceCommandMatcher`)**: khử dấu
///    tiếng Việt và so khớp từ khóa linh hoạt để nhận diện chính xác cả khi bộ
///    nhận diện offline trả về câu thiếu dấu hoặc dính từ.
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../tts/web_voice_bridge.dart';

/// Các lệnh điều khiển hỗ trợ qua giọng nói và phím cứng.
enum VoiceIntent {
  startGuard,
  stopGuard,
  describe,
  slower,
  faster,
  mute,
  unmute,
  spatialOn,
  spatialOff,
  status,
  simulate,
  switchCamera,
  pocketOn,
  pocketOff,
  torchOn,
  torchOff,
  torchAuto,
  themeLight,
  themeDark,
  themeSystem,
}

/// Khử dấu tiếng Việt về bảng chữ cái ASCII thường để so khớp bền vững trước
/// mọi biến thể chính tả hoặc lỗi dấu của bộ nhận diện giọng nói offline.
String stripViDiacritics(String input) {
  var s = input.toLowerCase().trim();
  const map = <String, String>{
    'à': 'a', 'á': 'a', 'ả': 'a', 'ã': 'a', 'ạ': 'a',
    'ă': 'a', 'ằ': 'a', 'ắ': 'a', 'ẳ': 'a', 'ẵ': 'a', 'ặ': 'a',
    'â': 'a', 'ầ': 'a', 'ấ': 'a', 'ẩ': 'a', 'ẫ': 'a', 'ậ': 'a',
    'è': 'e', 'é': 'e', 'ẻ': 'e', 'ẽ': 'e', 'ẹ': 'e',
    'ê': 'e', 'ề': 'e', 'ế': 'e', 'ể': 'e', 'ễ': 'e', 'ệ': 'e',
    'ì': 'i', 'í': 'i', 'ỉ': 'i', 'ĩ': 'i', 'ị': 'i',
    'ò': 'o', 'ó': 'o', 'ỏ': 'o', 'õ': 'o', 'ọ': 'o',
    'ô': 'o', 'ồ': 'o', 'ố': 'o', 'ổ': 'o', 'ỗ': 'o', 'ộ': 'o',
    'ơ': 'o', 'ờ': 'o', 'ớ': 'o', 'ở': 'o', 'ỡ': 'o', 'ợ': 'o',
    'ù': 'u', 'ú': 'u', 'ủ': 'u', 'ũ': 'u', 'ụ': 'u',
    'ư': 'u', 'ừ': 'u', 'ứ': 'u', 'ử': 'u', 'ữ': 'u', 'ự': 'u',
    'ỳ': 'y', 'ý': 'y', 'ỷ': 'y', 'ỹ': 'y', 'ỵ': 'y',
    'đ': 'd',
  };
  final buf = StringBuffer();
  for (var i = 0; i < s.length; i++) {
    final ch = s[i];
    buf.write(map[ch] ?? ch);
  }
  return buf
      .toString()
      .replaceAll(RegExp(r'[^a-z0-9\s]'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
}

class VoiceCommandMatcher {
  const VoiceCommandMatcher._();

  /// Phân tích một câu văn bản từ SpeechRecognizer sang [VoiceIntent].
  static VoiceIntent? match(String raw) {
    final norm = stripViDiacritics(raw);
    if (norm.isEmpty) return null;

    // 0. Chế độ Màn hình đen tiết kiệm pin (ưu tiên trước start/stop chung)
    if (_hasAny(norm, const [
      'mo man hinh',
      'bat man hinh',
      'sang man hinh',
      'thoat che do tui',
      'tat che do tui',
      'wake screen',
    ])) {
      return VoiceIntent.pocketOff;
    }
    if (_hasAny(norm, const [
      'tat man hinh',
      'che do tui',
      'man hinh den',
      'tiet kiem pin',
      'pocket mode',
      'black screen',
    ])) {
      return VoiceIntent.pocketOn;
    }

    // 0b. Đèn Flash trợ sáng ban đêm (ưu tiên trước lệnh bắt đầu/dừng chung)
    if (_hasAny(norm, const [
      'den tu dong',
      'flash tu dong',
      'tu dong bat den',
      'auto flash',
      'auto torch',
    ])) {
      return VoiceIntent.torchAuto;
    }
    if (_hasAny(norm, const [
      'bat den',
      'mo den',
      'bat flash',
      'mo flash',
      'den pin',
      'torch on',
      'flash on',
    ])) {
      return VoiceIntent.torchOn;
    }
    if (_hasAny(norm, const [
      'tat den',
      'tat flash',
      'dong den',
      'torch off',
      'flash off',
    ])) {
      return VoiceIntent.torchOff;
    }

    // 0c. Giao diện Sáng / Tối / Theo hệ thống
    if (_hasAny(norm, const [
      'giao dien tu dong',
      'che do giao dien tu dong',
      'giao dien theo may',
      'giao dien he thong',
      'system theme',
    ])) {
      return VoiceIntent.themeSystem;
    }
    if (_hasAny(norm, const [
      'che do sang',
      'giao dien sang',
      'nen sang',
      'bat giao dien sang',
      'light mode',
      'light theme',
    ])) {
      return VoiceIntent.themeLight;
    }
    if (_hasAny(norm, const [
      'che do toi',
      'giao dien toi',
      'nen toi',
      'bat giao dien toi',
      'dark mode',
      'dark theme',
    ])) {
      return VoiceIntent.themeDark;
    }

    // 1. Mô tả cảnh phía trước ("trước mặt có gì", "có gì phía trước", "mô tả")
    if (_hasAny(norm, const [
      'truoc mat',
      'co gi',
      'mo ta',
      'xung quanh',
      'phia truoc',
      'nhin giup',
      'describe',
      'what is ahead',
    ])) {
      return VoiceIntent.describe;
    }

    // 2. Âm thanh 3D / Radar Sonar
    if (_hasAny(norm, const ['tat 3d', 'tat am thanh vom', 'tat radar', 'tat sonar'])) {
      return VoiceIntent.spatialOff;
    }
    if (_hasAny(norm, const ['bat 3d', 'mo 3d', 'bat am thanh vom', 'bat radar', 'bat sonar'])) {
      return VoiceIntent.spatialOn;
    }

    // 3. Tốc độ đọc
    if (_hasAny(norm, const [
      'doc cham',
      'noi cham',
      'cham lai',
      'cham hon',
      'giam toc',
      'slower',
      'slow down',
    ])) {
      return VoiceIntent.slower;
    }
    if (_hasAny(norm, const [
      'doc nhanh',
      'noi nhanh',
      'nhanh len',
      'nhanh hon',
      'tang toc',
      'faster',
      'speed up',
    ])) {
      return VoiceIntent.faster;
    }

    // 4. Bật / tắt tiếng
    if (_hasAny(norm, const [
      'bat tieng',
      'mo tieng',
      'noi lai',
      'het im lang',
      'unmute',
    ])) {
      return VoiceIntent.unmute;
    }
    if (_hasAny(norm, const [
      'im lang',
      'tat tieng',
      'cam tieng',
      'giu im',
      'mute',
    ])) {
      return VoiceIntent.mute;
    }

    // 5. Dừng canh đường
    if (_hasAny(norm, const [
      'dung lai',
      'dung canh',
      'dung quet',
      'tat camera',
      'ngung quet',
      'nghi thoi',
      'stop',
    ]) || norm == 'dung' || norm == 'nghi') {
      return VoiceIntent.stopGuard;
    }

    // 6. Bắt đầu canh đường (hoặc đồng ý màn hình Consent lần đầu)
    if (_hasAny(norm, const [
      'bat dau',
      'canh duong',
      'mo camera',
      'quet duong',
      'bat camera',
      'dan duong',
      'dong y',
      'toi hieu',
      'cho toi dung',
      'start',
    ]) || norm == 'quet') {
      return VoiceIntent.startGuard;
    }

    // 7. Giả lập tình huống đường phố trên máy ảo
    if (_hasAny(norm, const [
      'gia lap',
      'mo phong',
      'tinh huong',
      'test vat can',
      'simulate',
    ])) {
      return VoiceIntent.simulate;
    }

    // 8. Đổi camera trước / sau
    if (_hasAny(norm, const [
      'doi camera',
      'xoay camera',
      'chuyen camera',
      'lat camera',
      'doi cam',
      'xoay cam',
      'chuyen cam',
      'lat cam',
      'camera truoc',
      'camera sau',
      'cam truoc',
      'cam sau',
      'switch camera',
      'flip camera',
    ])) {
      return VoiceIntent.switchCamera;
    }

    // 9. Kiểm tra trạng thái máy
    if (_hasAny(norm, const [
      'trang thai',
      'kiem tra',
      'bao cao',
      'suc khoe',
      'status',
    ])) {
      return VoiceIntent.status;
    }

    return null;
  }

  /// Duyệt danh sách ứng viên từ SpeechRecognizer và lấy lệnh khớp đầu tiên.
  static (VoiceIntent, String)? matchCandidates(Iterable<String> candidates) {
    for (final c in candidates) {
      final intent = match(c);
      if (intent != null) return (intent, c);
    }
    return null;
  }

  static bool _hasAny(String norm, List<String> phrases) {
    for (final p in phrases) {
      if (norm.contains(p)) return true;
    }
    return false;
  }
}

/// Cầu nối MethodChannel tới `MainActivity.kt` cho:
///  * Nhận diện giọng nói Offline (`android.speech.SpeechRecognizer`)
///  * Phím cứng Âm lượng đúp & nút tai nghe (`volume_up_double`, `volume_down_double`, `headset_hook`)
class ControlBridge {
  ControlBridge({
    required this.onHardwareShortcut,
    required this.onVoiceResult,
    required this.onVoiceStatus,
    this.onAmbientLux,
  }) {
    _channel.setMethodCallHandler(_handleCall);
  }

  static const MethodChannel _channel = MethodChannel('vocal_vision/control');

  final void Function(String shortcut) onHardwareShortcut;
  final void Function(List<String> candidates) onVoiceResult;
  final void Function(String status, String? detail) onVoiceStatus;
  final void Function(double lux)? onAmbientLux;

  Future<dynamic> _handleCall(MethodCall call) async {
    switch (call.method) {
      case 'onHardwareShortcut':
        final shortcut = call.arguments as String? ?? '';
        if (shortcut.isNotEmpty) onHardwareShortcut(shortcut);
      case 'onVoiceResult':
        if (call.arguments is Map) {
          final map = call.arguments as Map<Object?, Object?>;
          final rawList = map['candidates'];
          final candidates = <String>[
            if (rawList is List)
              for (final item in rawList)
                if (item is String && item.trim().isNotEmpty) item.trim(),
          ];
          onVoiceResult(candidates);
        }
      case 'onVoiceStatus':
        if (call.arguments is Map) {
          final map = call.arguments as Map<Object?, Object?>;
          final status = map['status'] as String? ?? '';
          final detail = map['detail'] as String?;
          onVoiceStatus(status, detail);
        }
      case 'onAmbientLux':
        final arg = call.arguments;
        if (arg is num) {
          onAmbientLux?.call(arg.toDouble());
        }
    }
  }

  Future<bool> startListening({String lang = 'vi'}) async {
    if (kIsWeb) {
      return startWebSpeechRecognition(
        lang: lang,
        onStatus: onVoiceStatus,
        onResult: onVoiceResult,
      );
    }
    if (defaultTargetPlatform != TargetPlatform.android) {
      return false;
    }
    try {
      final ok = await _channel.invokeMethod<bool>('startListening', <String, Object>{
        'lang': lang,
      });
      return ok ?? false;
    } catch (e) {
      debugPrint('ControlBridge.startListening failed: $e');
      return false;
    }
  }

  Future<void> stopListening() async {
    if (kIsWeb) {
      await stopWebSpeechRecognition();
      return;
    }
    if (defaultTargetPlatform != TargetPlatform.android) return;
    try {
      await _channel.invokeMethod<void>('stopListening');
    } catch (_) {}
  }

  Future<void> setPocketScreen(bool enabled) async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    try {
      await _channel.invokeMethod<void>('setPocketScreen', <String, Object>{
        'enabled': enabled,
      });
    } catch (e) {
      debugPrint('ControlBridge.setPocketScreen failed: $e');
    }
  }

  Future<void> setLightSensor(bool enabled) async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    try {
      await _channel.invokeMethod<void>('setLightSensor', <String, Object>{
        'enabled': enabled,
      });
    } catch (e) {
      debugPrint('ControlBridge.setLightSensor failed: $e');
    }
  }

  void dispose() {
    _channel.setMethodCallHandler(null);
  }
}
