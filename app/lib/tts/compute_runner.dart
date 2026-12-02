/// Abstraction chạy hàm nền an toàn cho cả native IO và Web.
library;

export 'compute_runner_stub.dart' if (dart.library.io) 'compute_runner_io.dart';
