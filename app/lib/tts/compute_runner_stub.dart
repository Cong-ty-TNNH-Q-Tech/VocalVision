/// Chạy trực tiếp bất đồng bộ trên Flutter Web (không có `dart:isolate`).
library;

Future<R> runInBackground<R>(R Function() fn) async => fn();
