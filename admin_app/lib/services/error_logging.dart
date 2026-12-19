import 'package:flutter/foundation.dart';

/// Quality-22: single place to report a caught error instead of silently
/// swallowing it with `catch (_)`. Best-effort paths that are genuinely
/// expected to fail (probing an unreachable relay, optional cache reads)
/// may keep a silent catch only with a comment explaining why; everything
/// else should call this so field failures are visible in logs/Crashlytics
/// breadcrumbs via the FlutterError handler installed in main().
void logCaughtError(String context, Object error, [StackTrace? stackTrace]) {
  debugPrint('[$context] $error');
  if (kDebugMode && stackTrace != null) {
    debugPrintStack(stackTrace: stackTrace, label: context);
  }
  FlutterError.reportError(
    FlutterErrorDetails(
      exception: error,
      stack: stackTrace,
      library: 'nca',
      context: ErrorDescription(context),
    ),
  );
}
