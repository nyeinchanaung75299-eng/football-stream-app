import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

const _channel = MethodChannel('football_stream/connectivity');

/// S3: offline/metered state for poll throttling. Android reports the
/// active network's metered capability (ACCESS_NETWORK_STATE is already
/// declared); other platforms report "unknown" as online/unmetered so
/// polling behavior is unchanged there.
Future<({bool offline, bool metered})> viewerConnectivityState() async {
  final state = await _viewerConnectivityState();
  _cached = state; // V-31: warm-up actually fills the cache
  _cachedAt = DateTime.now();
  return state;
}

Future<({bool offline, bool metered})> _viewerConnectivityState() async {
  if (defaultTargetPlatform != TargetPlatform.android) {
    // V3-42: unknown (iOS/desktop) is treated as metered for poll
    // throttling, not as confirmed unmetered.
    return (offline: false, metered: true);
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

/// Last known state, refreshed in the background when stale. main()
/// warms this before the first frame (V3-42), so the first poll uses
/// measured state instead of the online default.
({bool offline, bool metered}) viewerConnectivityCached() {
  final now = DateTime.now();
  if (_cachedAt == null ||
      now.difference(_cachedAt!) > const Duration(seconds: 15)) {
    _cachedAt = now;
    unawaited(viewerConnectivityState().then((state) => _cached = state));
  }
  return _cached;
}
