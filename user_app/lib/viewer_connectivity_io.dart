import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

const _channel = MethodChannel('football_stream/connectivity');

/// S3: offline/metered state for poll throttling. Android reports the
/// active network's metered capability (ACCESS_NETWORK_STATE is already
/// declared); other platforms report "unknown" as online/unmetered so
/// polling behavior is unchanged there.
Future<({bool offline, bool metered})> viewerConnectivityState() async {
  if (defaultTargetPlatform != TargetPlatform.android) {
    return (offline: false, metered: false);
  }
  try {
    final result =
        await _channel.invokeMapMethod<String, dynamic>('getState');
    return (
      offline: result?['offline'] == true,
      metered: result?['metered'] == true,
    );
  } catch (error) {
    debugPrint('[connectivity] state failed: $error');
    return (offline: false, metered: false);
  }
}

({bool offline, bool metered}) _cached = (offline: false, metered: false);
DateTime? _cachedAt;

/// Last known state, refreshed in the background when stale. Poll timers
/// stay synchronous (no awaited platform channel in the timer callback);
/// the first poll after launch uses the online default, later polls use
/// the measured state.
({bool offline, bool metered}) viewerConnectivityCached() {
  final now = DateTime.now();
  if (_cachedAt == null ||
      now.difference(_cachedAt!) > const Duration(seconds: 30)) {
    _cachedAt = now;
    unawaited(viewerConnectivityState().then((state) => _cached = state));
  }
  return _cached;
}
