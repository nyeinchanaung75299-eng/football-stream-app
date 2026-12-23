import 'dart:async';
import 'dart:math';
import 'package:flutter/foundation.dart';

import 'viewer_connectivity.dart';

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
  Future<void>? _queuedForce;
  int _autoRetriesUsed = 0;
  // V9: retries pause while the owning tab is offstage/background.
  bool _active = true;
  bool get active => _active;

  void setActive(bool value) {
    if (_active == value) return;
    _active = value;
    if (!value) {
      _retryTimer?.cancel();
      _retryTimer = null;
    } else if (_error != null && _pending == null) {
      _scheduleAutoRetry();
    }
  }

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

  /// V-19: replace loaded data with a locally-derived update (e.g. one
  /// realtime row merged in) without a network refresh. No-op before
  /// the first successful load, so it can never fabricate a feed.
  void updateData(T Function(T current) update) {
    final current = _data;
    if (_disposed || current == null) return;
    _data = update(current);
    notifyListeners();
  }

  void _scheduleAutoRetry() {
    if (_disposed || !_active || _autoRetriesUsed >= autoRetryDelays.length) {
      return;
    }
    if (viewerConnectivityCached().offline) {
      // V3-19: wait for connectivity without consuming retry budget.
      _retryTimer?.cancel();
      _retryTimer = Timer(const Duration(seconds: 30), _scheduleAutoRetry);
      return;
    }
    // V9: jitter so tabs/devices do not retry in lockstep after an outage.
    final base = autoRetryDelays[_autoRetriesUsed++];
    final delay = base * (0.8 + Random().nextDouble() * 0.4);
    _retryTimer?.cancel();
    _retryTimer = Timer(delay, () {
      if (_disposed || !_active) return;
      // No retry storm while offline; the next manual/tab refresh or
      // poll after reconnect drives recovery.
      if (viewerConnectivityCached().offline) {
        _scheduleAutoRetry();
        return;
      }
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
      if (!force) return pending;
      // V3-19: at most one queued forced refresh, however often tapped.
      return _queuedForce ??= pending.then((_) {
        _queuedForce = null;
        return refresh(force: true);
      });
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

/// V3-7/V3-57: first non-null success wins; an early error never beats
/// a pending success. Errors only surface when every future fails.
Future<T?> firstSuccessOrNull<T>(List<Future<T?>> futures) {
  final completer = Completer<T?>();
  var remaining = futures.length;
  Object? lastError;
  if (remaining == 0) return Future.value(null);
  for (final future in futures) {
    future.then((value) {
      if (value != null && !completer.isCompleted) {
        completer.complete(value);
      } else if (--remaining == 0 && !completer.isCompleted) {
        if (lastError != null) {
          completer.completeError(lastError!);
        } else {
          completer.complete(null);
        }
      }
    }, onError: (Object error) {
      lastError = error;
      if (--remaining == 0 && !completer.isCompleted) {
        completer.completeError(error);
      }
    });
  }
  return completer.future;
}
