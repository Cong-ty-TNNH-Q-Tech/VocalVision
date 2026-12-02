/// Barrel file: giữ nguyên API công khai của `speech_worker.dart` cho cả IO và Web.
library;

export 'speech_worker_stub.dart'
    if (dart.library.io) 'speech_worker_io.dart'
    show SpeechWorker;
export 'speech_worker_types.dart';
