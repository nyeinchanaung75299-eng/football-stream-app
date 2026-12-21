import 'dart:js_interop';
import 'error_logging.dart';

/// W3-4: on web the shell (user_app/web/index.html) owns the single PostHog
/// init; Dart captures through this bridge instead of double-initialising
/// posthog_flutter with a second config.
@JS('ncaCaptureAnalytics')
external void _capture(JSString eventName, JSString propertiesJson);

@JS('ncaSetAnalyticsOptOut')
external void _setOptOut(JSBoolean value);

void captureAnalyticsWeb(String eventName, String propertiesJson) {
  try {
    _capture(eventName.toJS, propertiesJson.toJS);
  } catch (error, stack) {
      logCaughtError('analytics_bridge_web', error, stack);
    // Analytics is best-effort only.
  }
}

void setAnalyticsOptOutWeb(bool value) {
  try {
    _setOptOut(value.toJS);
  } catch (error, stack) {
      logCaughtError('analytics_bridge_web', error, stack);
    // The persisted preference still applies on next load.
  }
}
