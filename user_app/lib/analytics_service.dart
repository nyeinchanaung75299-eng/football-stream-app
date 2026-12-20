import 'dart:async';

import 'package:flutter/foundation.dart';

import 'network_endpoints.dart';
import 'package:posthog_flutter/posthog_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// V16: analytics is fire-and-forget. [capture] never blocks the caller
/// (update check, player open, feed load); events are queued best-effort.
/// Route properties are reduced to a class (cloudflare/vercel/supabase/
/// github/direct) so provider hostnames never leave the device, lifecycle
/// and error auto-tracking are off (V17: Crashlytics is the one error
/// pipeline), and the user can opt out in Settings.
class AnalyticsService {
  AnalyticsService._();

  static const _projectToken =
      'phc_quTeE4uCQa8G5MtSoVg6tgYjWULipCWMo8R38RsnijL6';
  static const _host = posthogHost;
  static const _optOutKey = 'nca_analytics_opt_out_v1';

  static bool _ready = false;
  static bool _optedOut = false;
  static bool get optedOut => _optedOut;

  /// Reduce any host/URL to a route class; never send the hostname itself.
  @visibleForTesting
  static String routeClass(String value) {
    final parsedHost = Uri.tryParse(value)?.host ?? '';
    final host = (parsedHost.isEmpty ? value : parsedHost).toLowerCase();
    if (host.contains('vercel')) return 'vercel';
    if (host.contains('supabase')) return 'supabase';
    if (host.contains('github')) return 'github';
    if (host.contains('workers.dev') ||
        host.contains('cloudflare') ||
        host.endsWith('.us.ci') ||
        host.endsWith('.ccwu.cc')) {
      return 'cloudflare';
    }
    return 'direct';
  }

  @visibleForTesting
  static Map<String, Object> sanitiseProperties(
    Map<String, Object>? properties,
  ) {
    final result = <String, Object>{};
    properties?.forEach((key, value) {
      final lower = key.toLowerCase();
      if (lower == 'route' || lower == 'host' || lower == 'hostname') {
        result['route_class'] = routeClass(value.toString());
      } else if (lower == 'url' || lower.endsWith('_url')) {
        result['route_class'] = routeClass(value.toString());
      } else {
        result[key] = value;
      }
    });
    return result;
  }

  static Future<void> initialize() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      _optedOut = prefs.getBool(_optOutKey) ?? false;
      if (_optedOut || _projectToken.isEmpty) return;
      final config = PostHogConfig(_projectToken);
      config.host = _host;
      config.debug = kDebugMode;
      // V16/V17: no lifecycle auto-events, no second error pipeline.
      config.captureApplicationLifecycleEvents = false;
      config.surveys = false;
      config.sessionReplay = false;
      config.errorTrackingConfig.captureFlutterErrors = false;
      config.errorTrackingConfig.capturePlatformDispatcherErrors = false;
      await Posthog().setup(config).timeout(const Duration(seconds: 3));
      _ready = true;
      // Super-properties also tag automatic exception events. Custom capture
      // properties alone only tagged our explicit events, leaving crashes
      // without an Admin/Viewer or Web/native breakdown.
      await Future.wait([
        Posthog().register('app', 'nca_viewer'),
        Posthog().register(
          'platform',
          kIsWeb ? 'web' : defaultTargetPlatform.name,
        ),
      ]).timeout(const Duration(seconds: 1));
      unawaited(capture('app opened'));
    } catch (_) {
      // Analytics must never block app startup.
    }
  }

  /// Persist the opt-out. Takes full effect immediately for our explicit
  /// events; PostHog setup is skipped entirely on the next launch.
  static Future<void> setOptedOut(bool value) async {
    _optedOut = value;
    if (value) _ready = false;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_optOutKey, value);
    } catch (error) {
      debugPrint('[analytics] opt-out persist failed: $error');
    }
    if (!value) unawaited(initialize());
  }

  /// Fire-and-forget: returns immediately, sends in the background.
  static Future<void> capture(
    String eventName, {
    Map<String, Object>? properties,
  }) {
    if (!_ready || _optedOut) return Future<void>.value();
    unawaited(_send(eventName, properties));
    return Future<void>.value();
  }

  static Future<void> _send(
    String eventName,
    Map<String, Object>? properties,
  ) async {
    try {
      await Posthog()
          .capture(
            eventName: eventName,
            properties: <String, Object>{
              'app': 'nca_viewer',
              'platform': kIsWeb ? 'web' : defaultTargetPlatform.name,
              ...sanitiseProperties(properties),
            },
          )
          .timeout(const Duration(seconds: 1));
    } catch (_) {
      // Analytics is best-effort only.
    }
  }
}
