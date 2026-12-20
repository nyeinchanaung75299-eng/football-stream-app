import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// VPN presence is a *hint only*: VPN-off is not proof that
/// Cloudflare/independent routes are unreachable, so it must never reorder
/// routes to Vercel-first by itself. Routing follows verified reachability.
/// Null preserves the existing reachability policy on web, iOS and shells
/// without a default network. This signal never changes identity or writes.
///
/// Shared Viewer/Admin implementation (Q2-18): listenable [state] with
/// debounce (Viewer V1/V2), [generation]/[changes] for route-keyed caches,
/// [ready] first-signal future and channel reconnect (Admin A-13).
class VpnRoute {
  static final ValueNotifier<bool?> state = ValueNotifier<bool?>(null);
  static bool? get active => state.value;
  static bool get preferRelay => active == false;

  /// Bumped whenever the signal actually changes so route-keyed caches can
  /// tell their entries were fetched over the old network state (A-13).
  static int generation = 0;
  static final _changes = StreamController<bool?>.broadcast();
  static Stream<bool?> get changes => _changes.stream;

  static Completer<void>? _first;
  static bool _listening = false;
  static bool _initialized = false;
  static StreamSubscription<dynamic>? _subscription;
  static Timer? _reconnect;
  static Timer? _debounce;

  /// Resolves once the first signal arrives (or immediately off Android).
  /// Callers that must route by VPN state await this with their own timeout
  /// instead of blocking the first frame in main() (A-13).
  static Future<void> get ready => _first?.future ?? Future<void>.value();

  static void _apply(bool? value) {
    if (value == state.value && _first?.isCompleted == true) return;
    final changed = value != state.value;
    state.value = value;
    if (changed) {
      generation++;
      if (!_changes.isClosed) _changes.add(value);
    }
    if (_first != null && !_first!.isCompleted) _first!.complete();
  }

  static void _set(bool? value, {bool immediate = false}) {
    if (immediate) {
      _debounce?.cancel();
      _apply(value);
      return;
    }
    // Debounce flapping (network handover reports VPN off/on in bursts) so
    // route caches are not invalidated repeatedly mid-session.
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 500), () => _apply(value));
  }

  static void _listen() {
    if (_listening) return;
    _listening = true;
    _subscription =
        const EventChannel('nca/default_vpn').receiveBroadcastStream().listen(
      (value) => _set(value is bool ? value : null,
          immediate: _first?.isCompleted != true),
      onError: (Object _) => _scheduleReconnect(),
      onDone: _scheduleReconnect,
    );
  }

  static void _scheduleReconnect() {
    // Keep the last known value instead of pinning routing to "unknown"
    // forever; retry the channel with a fixed backoff (A-13).
    _listening = false;
    if (_first != null && !_first!.isCompleted) _first!.complete();
    _reconnect?.cancel();
    _reconnect = Timer(const Duration(seconds: 5), _listen);
  }

  static Future<void> initialize() async {
    if (_initialized) return;
    _initialized = true;
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    _first ??= Completer<void>();
    _listen();
    await ready.timeout(
      const Duration(milliseconds: 300),
      onTimeout: () {},
    );
  }

  @visibleForTesting
  static void debugSetActive(bool? value) => _apply(value);

  @visibleForTesting
  static void setForTest(bool? value) => _set(value, immediate: true);

  @visibleForTesting
  static Future<void> disposeForTest() async {
    _debounce?.cancel();
    _reconnect?.cancel();
    await _subscription?.cancel();
    _subscription = null;
    _listening = false;
    _initialized = false;
    _first = null;
  }
}
