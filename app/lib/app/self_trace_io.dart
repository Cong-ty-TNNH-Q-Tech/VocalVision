/// Hỗ trợ ghi dấu vết self-test và thoát tiến trình trên nền tảng IO.
library;

import 'dart:io';

void writeSelfTrace(String logOverride, String step) {
  try {
    final path = logOverride.isNotEmpty
        ? logOverride
        : '${Directory.systemTemp.path}${Platform.pathSeparator}vocal_vision_selftest.log';
    File(path).writeAsStringSync(
      '${DateTime.now().toIso8601String()}  $step\n',
      mode: FileMode.append,
      flush: true,
    );
  } catch (_) {
    // không được làm sập app chỉ vì không ghi được log
  }
}

void exitSelfTest(int code) => exit(code);
