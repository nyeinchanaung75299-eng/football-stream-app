import 'package:flutter/foundation.dart';

/// Structured redaction (A-29): emails, JWTs, URL userinfo/query, key
/// fields and long tokens. Short IDs stay readable for debugging.
String redactedErrorText(Object error) {
  var text = error.toString();
  // URL userinfo first: otherwise the email pattern below eats
  // "pass@host.example" and the host is lost with the password.
  text = text.replaceAllMapped(
      RegExp(r'(https?://)[^/\s:@]+(?::[^/\s@]*)?@'), (m) => '${m[1]}•••@');
  text = text.replaceAll(
      RegExp(r'[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}'), '•••@•••');
  text = text.replaceAll(
      RegExp(r'eyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+'),
      '•••jwt•••');
  text = text.replaceAllMapped(
      RegExp(r'([?&](?:token|key|sig|signature|auth|expires|exp)=)[^&\s]+',
          caseSensitive: false),
      (m) => '${m[1]}•••');
  text = text.replaceAllMapped(
      RegExp(
          r'((?:key_id|key_data|authorization|password|secret|refresh_token)["\s:=]+)[^",\s}]+',
          caseSensitive: false),
      (m) => '${m[1]}•••');
  text = text.replaceAll(RegExp(r'[A-Za-z0-9+/=_-]{40,}'), '•••');
  return text;
}

/// Single place to report a caught error instead of silently swallowing it
/// with a silent catch. Best-effort paths that are genuinely expected to fail
/// (probing an unreachable relay, optional cache reads) may keep a silent
/// catch only with a comment explaining why.
///
/// The error is redacted before it reaches logs, so URLs/tokens never
/// leak (A-29). Handled errors are not reported through FlutterError:
/// that would turn expected failures into Crashlytics fatals.
void logCaughtError(String context, Object error, [StackTrace? stackTrace]) {
  final redacted = redactedErrorText(error);
  debugPrint('[$context] $redacted');
  if (kDebugMode && stackTrace != null) {
    // Never debugPrintStack here: it parses every frame with
    // StackFrame.fromStackTraceLine and asserts on frames without a
    // source location (e.g. "#7 GatewayRequest.run ()", seen in CI).
    // That assertion escaped the catch block that called us and turned
    // handled errors into uncaught test/app failures. Print the raw
    // frames instead; logging must never throw.
    try {
      final frames = stackTrace.toString().split('\n').take(12).join('\n');
      debugPrint('$context\n$frames');
    } catch (_) {
      // Best-effort diagnostics only; the redacted error above is logged.
    }
  }
}
