import 'dart:async';
import 'error_logging.dart';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'analytics_bridge.dart';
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
  static bool _optOutKnown = false;
  static bool _initializing = false;
  static bool _initialized = false;
  static bool _appOpenedSent = false;
  static final List<(String, Map<String, Object>?)> _queue = [];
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
    // V3-39: property allowlist; unknown keys (incl. native playerEvent
    // passthrough) are dropped, strings capped.
    const allowed = {
      'manual', 'reason', 'current_build', 'latest_build', 'version',
      'mandatory', 'sha256_verified', 'source', 'match_count', 'latency_ms',
      'match_id', 'league', 'is_live', 'advertised_lines', 'viewer_tab',
      'resolved_lines', 'resolution_ms', 'count', 'line_count',
      'selected_index', 'stream_type', 'resolution',
      'health_status', 'line_id', 'tap_to_first_frame_ms', 'startup_ms',
      'buffering_ms', 'error_code', 'from_index', 'to_index',
    };
    properties?.forEach((key, value) {
      final lower = key.toLowerCase();
      if (lower == 'route' || lower == 'host' || lower == 'hostname' ||
          lower == 'url' || lower.endsWith('_url')) {
        result['route_class'] = routeClass(value.toString());
      } else if (allowed.contains(key)) {
        result[key] = value is String && value.length > 64
            ? value.substring(0, 64)
            : value;
      }
    });
    return result;
  }

  static Future<void> initialize() async {
    // V-30: idempotent — opt-in after opt-out must not re-setup PostHog
    // or re-emit 'app opened' twice in one session.
    if (_initializing || _initialized) return;
    _initializing = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      _optedOut = prefs.getBool(_optOutKey) ?? false;
      _optOutKnown = true;
      if (_optedOut) {
        _queue.clear(); // pre-init captures must never send after opt-out
        return;
      }
      if (_projectToken.isEmpty) return;
      if (kIsWeb) {
        // W3-4: single web init lives in the shell; Dart only bridges
        // captures to it. No posthog_flutter setup on web.
        _ready = true;
        _initialized = true;
        final queuedWeb = List.of(_queue);
        _queue.clear();
        for (final (event, properties) in queuedWeb) {
          unawaited(_send(event, properties));
        }
        if (!_appOpenedSent) { _appOpenedSent = true; unawaited(capture('app opened')); }
        return;
      }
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
      _initialized = true;
      // V3-39: flush events captured before the SDK was ready.
      final queued = List.of(_queue);
      _queue.clear();
      for (final (event, properties) in queued) {
        unawaited(_send(event, properties));
      }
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
      if (!_appOpenedSent) { _appOpenedSent = true; unawaited(capture('app opened')); }
    } catch (error, stack) {
      logCaughtError('analytics_service', error, stack);
      // Analytics must never block app startup.
    } finally {
      _initializing = false;
    }
  }

  /// Persist the opt-out. Takes full effect immediately for our explicit
  /// events; PostHog setup is skipped entirely on the next launch.
  static Future<void> setOptedOut(bool value) async {
    _optedOut = value;
    _optOutKnown = true;
    if (!value) _initialized = false; // allow one clean re-init on opt-in
    if (value) {
      _ready = false;
      _queue.clear();
      // V3-39: actually stop the SDK, not only our explicit events.
      try {
        await Posthog().optOut().timeout(const Duration(seconds: 1));
      } catch (error) {
        debugPrint('[analytics] optOut failed: $error');
      }
    }
    // W3-4: tell the web shell immediately so player events stop too.
    if (kIsWeb) setAnalyticsOptOutWeb(value);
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
    if (_optedOut) return Future<void>.value();
    if (!_ready) {
      // Before opt-out state is known, queue is cleared in initialize()
      // if the stored preference is opted out (V-30).
      if (_optOutKnown && _queue.length >= 20) _queue.removeAt(0);
      if (_queue.length >= 20) _queue.removeAt(0); // drop oldest, not newest
      _queue.add((eventName, properties));
      return Future<void>.value();
    }
    unawaited(_send(eventName, properties));
    return Future<void>.value();
  }

  static Future<void> _send(
    String eventName,
    Map<String, Object>? properties,
  ) async {
    try {
      if (kIsWeb) {
        captureAnalyticsWeb(
          eventName,
          jsonEncode(<String, Object>{
            'app': 'nca_viewer',
            'platform': 'web',
            ...sanitiseProperties(properties),
          }),
        );
        return;
      }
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
    } catch (error, stack) {
      logCaughtError('analytics_service', error, stack);
      // Analytics is best-effort only.
    }
  }
}
