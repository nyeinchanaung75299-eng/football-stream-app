import 'dart:async';

import 'package:flutter/foundation.dart';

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
  static void setOptedOut(bool value) {
    _optedOut = value;
    if (value) {
      _ready = false;
      readyListenable.value = false;
    }
  }

  static Future<void> initialize() async {
    try {
      final config = PostHogConfig(_projectToken);
      config.host = _host;
      config.debug = kDebugMode;
      config.captureApplicationLifecycleEvents = true;
      config.surveys = false;
      config.sessionReplay = false;
      config.errorTrackingConfig.captureFlutterErrors = true;
      config.errorTrackingConfig.capturePlatformDispatcherErrors = true;
      await Posthog().setup(config).timeout(const Duration(seconds: 3));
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
    } catch (_) {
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
      } catch (_) {
        // Admin workflows must never depend on analytics delivery.
      }
    }());
  }
}
