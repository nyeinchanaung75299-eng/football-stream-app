import 'dart:async';
import 'package:flutter/foundation.dart';

/// Preserve successful data during refreshes and temporary network failures.
/// An empty successful response still replaces the previous data.
///
/// On failure (timeout/outage) the last-good data stays on screen and a
/// bounded background retry runs automatically: at most [maxAutoRetries]
/// attempts with backoff, then it stops until the next manual refresh.
/// Retries are client-side only and reuse the normal gated route policy,
/// so they do not add polling or shift traffic onto the Vercel fallback.
class LiveFeedController<T> extends ChangeNotifier {
  LiveFeedController(
    this.load, {
    T? initialData,
    this.autoRetryDelays = const [
      Duration(seconds: 10),
      Duration(seconds: 25),
      Duration(seconds: 60),
    ],
  }) : _data = initialData;

  final Future<T> Function() load;

  /// Bounded automatic retry schedule after a failed load.
  final List<Duration> autoRetryDelays;

  T? _data;
  Object? _error;
  Future<void>? _pending;
  bool _loading = false;
  bool _disposed = false;
  Timer? _retryTimer;
  int _autoRetriesUsed = 0;

  T? get data => _data;
  Object? get error => _error;
  bool get hasData => _data != null;
  bool get loading => _loading;
  DateTime? _lastSuccessAt;
  DateTime? get lastSuccessAt => _lastSuccessAt;

  /// Paint a persisted snapshot without waiting for the current API request.
  /// Never replace an authoritative successful response, even an empty list.
  void seedIfMissing(T snapshot) {
    if (_disposed || _data != null) return;
    _data = snapshot;
    notifyListeners();
  }

  void _scheduleAutoRetry() {
    if (_disposed || _autoRetriesUsed >= autoRetryDelays.length) return;
    final delay = autoRetryDelays[_autoRetriesUsed++];
    _retryTimer?.cancel();
    _retryTimer = Timer(delay, () {
      if (_disposed) return;
      unawaited(refresh());
    });
  }

  Future<void> refresh({bool force = false}) {
    if (_disposed) return Future<void>.value();
    if (force) {
      // A manual refresh restarts the bounded retry budget.
      _autoRetriesUsed = 0;
      _retryTimer?.cancel();
    }
    final pending = _pending;
    if (pending != null) {
      // Viewer-38c: a manual (forced) refresh must not silently coalesce
      // into an earlier silent one; queue one fresh attempt after it.
      return force
          ? pending.then((_) => refresh(force: true))
          : pending;
    }

    final completed = Completer<void>();
    _pending = completed.future;
    _loading = true;
    // Keep the prior error visible until this attempt resolves so the
    // stale/offline banner does not flicker or re-announce (Viewer-38c).
    notifyListeners();
    unawaited(() async {
      var failed = false;
      try {
        final next = await load();
        if (!_disposed) {
          _data = next;
          _error = null;
          _lastSuccessAt = DateTime.now();
          _autoRetriesUsed = 0;
          _retryTimer?.cancel();
        }
      } catch (error) {
        failed = true;
        if (!_disposed) _error = error;
      } finally {
        _pending = null;
        _loading = false;
        if (!_disposed) notifyListeners();
        completed.complete();
        if (failed) _scheduleAutoRetry();
      }
    }());
    return completed.future;
  }

  @override
  void dispose() {
    _disposed = true;
    _retryTimer?.cancel();
    super.dispose();
  }
}
