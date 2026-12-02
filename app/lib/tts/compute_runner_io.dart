/// Chạy tác vụ nặng trên background isolate ở nền tảng IO.
library;

import 'dart:isolate';

Future<R> runInBackground<R>(R Function() fn) => Isolate.run(fn);
