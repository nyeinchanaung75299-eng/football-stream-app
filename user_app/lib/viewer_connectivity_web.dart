import 'dart:js_interop';

import 'package:flutter/foundation.dart';

@JS('navigator.onLine')
external bool? get _onLine;

@JS('navigator.connection.saveData')
external bool? get _saveData;

@JS('navigator.connection.effectiveType')
external String? get _effectiveType;

/// S3 (web): offline from navigator.onLine; metered from Data Saver or a
/// 2g-class effective connection type when the browser exposes it.
Future<({bool offline, bool metered})> viewerConnectivityState() async {
  var offline = false;
  var metered = false;
  try {
    offline = _onLine == false;
  } catch (error) {
    debugPrint('[connectivity] onLine failed: $error');
  }
  try {
    metered = _saveData == true ||
        _effectiveType == 'slow-2g' ||
        _effectiveType == '2g';
  } catch (error) {
    debugPrint('[connectivity] connection failed: $error');
  }
  return (offline: offline, metered: metered);
}

/// Web state is synchronous; same cached API as native.
({bool offline, bool metered}) viewerConnectivityCached() {
  var offline = false;
  var metered = false;
  try {
    offline = _onLine == false;
  } catch (error) {
    debugPrint('[connectivity] onLine failed: $error');
  }
  try {
    metered = _saveData == true ||
        _effectiveType == 'slow-2g' ||
        _effectiveType == '2g';
  } catch (error) {
    debugPrint('[connectivity] connection failed: $error');
  }
  return (offline: offline, metered: metered);
}
