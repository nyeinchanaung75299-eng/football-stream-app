import 'dart:js_interop';
import 'error_logging.dart';

import 'package:flutter/foundation.dart';

@JS('window.addEventListener')
external void _addWindowListener(String type, JSFunction callback);

@JS('navigator.connection.addEventListener')
external void _addConnectionListener(String type, JSFunction callback);

@JS('navigator.onLine')
external bool? get _onLine;

@JS('navigator.connection.saveData')
external bool? get _saveData;

@JS('navigator.connection.effectiveType')
external String? get _effectiveType;

/// S3/W-21 (web): offline from navigator.onLine; metered from Data
/// Saver or a slow-2g/2g/3g effective connection type when exposed.
/// Safari/Firefox lack navigator.connection: metered stays false there
/// (unknown), but online/offline events still update the cache.
({bool offline, bool metered}) _readState() {
  var offline = false;
  var metered = false;
  try {
    offline = _onLine == false;
  } catch (error) {
    debugPrint('[connectivity] onLine failed: $error');
  }
  try {
    metered = _saveData == true ||
        const {'slow-2g', '2g', '3g'}.contains(_effectiveType);
  } catch (error) {
    debugPrint('[connectivity] connection failed: $error');
  }
  return (offline: offline, metered: metered);
}

({bool offline, bool metered})? _cached;
bool _listenersInstalled = false;

void _installListeners() {
  if (_listenersInstalled) return;
  _listenersInstalled = true;
  void refresh() => _cached = _readState();
  try {
    _addWindowListener('online', refresh.toJS);
    _addWindowListener('offline', refresh.toJS);
  } catch (error) {
    debugPrint('[connectivity] online/offline listener failed: $error');
  }
  try {
    _addConnectionListener('change', refresh.toJS);
  } catch (error, stack) {
      logCaughtError('viewer_connectivity_web', error, stack);
    // navigator.connection absent (Safari/Firefox): online/offline only.
  }
}

Future<({bool offline, bool metered})> viewerConnectivityState() async {
  _installListeners();
  return _cached = _readState();
}

/// Web state is synchronous; same cached API as native. The cache is
/// kept fresh by online/offline/connection-change listeners (W-21).
({bool offline, bool metered}) viewerConnectivityCached() {
  _installListeners();
  return _cached ??= _readState();
}
