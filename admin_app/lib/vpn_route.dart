import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Null preserves the existing reachability policy on web, iOS and shells
/// without a default network. This signal never changes identity or writes.
class VpnRoute {
  static bool? _active;
  static bool? get active => _active;
  static bool get preferRelay => active == false;

  static Future<void> initialize() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    final first = Completer<void>();
    void update(bool? value) {
      _active = value;
      if (!first.isCompleted) first.complete();
    }

    const EventChannel('nca/default_vpn').receiveBroadcastStream().listen(
      (value) => update(value is bool ? value : null),
      onError: (Object _) => update(null),
      onDone: () => update(null),
    );
    await first.future.timeout(
      const Duration(milliseconds: 300),
      onTimeout: () {},
    );
  }
}
