// Shared Admin/Viewer copy (Q3-20); per-app files re-export this.
import 'dart:async';

enum ApkAction { install, save, share }

class ApkDownloadCancellation {
  final _request = Completer<void>();

  Future<void> get signal => _request.future;
  bool get isCancelled => _request.isCompleted;

  void cancel() {
    if (!isCancelled) _request.complete();
  }
}

class ApkDownloadCancelled implements Exception {
  const ApkDownloadCancelled();
}
