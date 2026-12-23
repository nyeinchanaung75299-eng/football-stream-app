import 'dart:async';
import 'services/error_logging.dart';

import 'package:flutter/foundation.dart';

import 'package:shared_preferences/shared_preferences.dart';
import 'network_endpoints.dart';
import 'package:posthog_flutter/posthog_flutter.dart';

class AnalyticsService {
  AnalyticsService._();

  static const _projectToken =
      'phc_quTeE4uCQa8G5MtSoVg6tgYjWULipCWMo8R38RsnijL6';
  static const _host = posthogHost;

  static bool _ready = false;
  static bool get isReady => _ready;
  static final readyListenable = ValueNotifier<bool>(false);
  static bool _optedOut = false;
  static bool get optedOut => _optedOut;
  static final optedOutListenable = ValueNotifier<bool>(false);
  static const _optOutKey = 'nca_admin_analytics_opted_out';
  // A3-14/A3-31: persisted opt-out wired to PostHog optOut/optIn.
  static Future<void> setOptedOut(bool value) async {
    _optedOut = value;
    optedOutListenable.value = value;
    if (value) { _ready = false; readyListenable.value = false; }
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_optOutKey, value);
    } catch (error) {
      debugPrint('[analytics] opt-out persist failed (${error.runtimeType})');
    }
    try {
      if (value) { await Posthog().optOut(); }
      else { await Posthog().optIn(); _ready = true; readyListenable.value = true; }
    } catch (error) {
      debugPrint('[analytics] opt-out/in failed (${error.runtimeType})');
    }
  }

  static Future<void> initialize() async {
    try {
      try {
        final prefs = await SharedPreferences.getInstance();
        _optedOut = prefs.getBool(_optOutKey) ?? false;
        optedOutListenable.value = _optedOut;
      } catch (error) {
        debugPrint('[analytics] opt-out load failed (${error.runtimeType})');
      }
      final config = PostHogConfig(_projectToken);
      config.host = _host;
      config.debug = kDebugMode;
      config.captureApplicationLifecycleEvents = !_optedOut;
      config.surveys = false;
      config.sessionReplay = false;
      config.errorTrackingConfig.captureFlutterErrors = !_optedOut;
      config.errorTrackingConfig.capturePlatformDispatcherErrors = !_optedOut;
      await Posthog().setup(config).timeout(const Duration(seconds: 3));
      if (_optedOut) {
        try { await Posthog().optOut(); } catch (error) {
          debugPrint('[analytics] opt-out failed (${error.runtimeType})');
        }
        return;
      }
      // Super-properties also tag automatic exception events. Custom capture
      // properties alone only tagged our explicit events, leaving crashes
      // without an Admin/Viewer or Web/native breakdown.
      await Future.wait([
        Posthog().register('app', 'nca_admin'),
        Posthog()
            .register('platform', kIsWeb ? 'web' : defaultTargetPlatform.name),
      ]).timeout(const Duration(seconds: 1));
      // Ready only after setup + register both succeeded (A-36).
      _ready = !_optedOut;
      readyListenable.value = _ready;
      unawaited(capture('admin app opened'));
    } catch (error, stack) {
      logCaughtError('analytics service', error, stack);
      // Analytics must never block Admin startup.
    }
  }

  static Future<void> capture(
    String eventName, {
    Map<String, Object>? properties,
  }) async {
    if (!_ready || _optedOut) return;
    // Never block UI paths on analytics delivery (A-36).
    unawaited(() async {
      try {
        await Posthog().capture(
        eventName: eventName,
        properties: <String, Object>{
          'app': 'nca_admin',
          'platform': kIsWeb ? 'web' : defaultTargetPlatform.name,
          ...?properties,
        },
        ).timeout(const Duration(seconds: 1));
      } catch (error, stack) {
        logCaughtError('analytics service', error, stack);
        // Admin workflows must never depend on analytics delivery.
      }
    }());
  }
}
