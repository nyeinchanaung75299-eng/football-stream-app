import 'dart:async';

import 'package:flutter/material.dart';

import 'viewer_language.dart';

// Surface only locally-authored, fixed source error text. Never echo raw
// upstream exceptions, private stream URLs, tokens, or response payloads.
String safeLineLoadError(Object? error, [BuildContext? context]) {
  // V3-44: localised, fixed text only.
  if (error is TimeoutException) {
    return context == null
        ? 'Loading lines timed out. Check your connection and retry.'
        : viewerText(
            context,
            'Loading lines timed out. Check your connection and retry.',
            'လိုင်းဖွင့်ရန် အချိန်ကြာနေသည်။ အင်တာနက် စစ်ပြီး ပြန်စမ်းပါ။');
  }
  return context == null
      ? 'Could not load lines. Check your connection and try again.'
      : viewerText(context,
          'Could not load lines. Check your connection and try again.',
          'လိုင်းများ ဖွင့်မရပါ။ အင်တာနက် စစ်ပြီး ပြန်စမ်းပါ။');
}

/// Dismissing the loading dialog cancels opening the chooser. Only remove our
/// own route when the request completes, never the page beneath it.
/// Viewer-38d: timeout/failure offers a persistent Retry that re-runs the
/// load and returns its result to the original caller.
Future<T?> loadPlayerSources<T>(
  BuildContext context,
  Future<T> Function() load, {
  void Function()? onCancelled,
  void Function(Object)? onFailure,
}) async {
  Future<T>? inFlight;
  while (true) {
    final navigator = Navigator.of(context, rootNavigator: true);
    final route = DialogRoute<void>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => AlertDialog(
        content: Row(
          children: [
            const SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(strokeWidth: 2.5),
            ),
            const SizedBox(width: 16),
            Flexible(
              child: Text(viewerText(
                  dialogContext, 'Loading lines…', 'လိုင်းများ ဖွင့်နေပါတယ်…')),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: Text(viewerText(dialogContext, 'Cancel', 'ပယ်ဖျက်မယ်')),
          ),
        ],
      ),
    );
    unawaited(navigator.push(route));
    var loadFinished = false;
    final popped = Completer<void>();
    unawaited(
      route.popped.then((_) {
        if (!loadFinished) onCancelled?.call();
        if (!popped.isCompleted) popped.complete();
      }),
    );
    T? result;
    Object? failure;
    var cancelled = false;
    try {
      // V-12: timeout cancels the source operation, so Retry must start
      // a fresh load — never await the cancelled in-flight future.
      inFlight ??= load();
      result = await Future.any<T?>([
        inFlight.then<T?>((v) => v),
        // V2-11: Cancel returns immediately, not after load/timeout.
        popped.future.then<T?>((_) => null),
      ]).timeout(const Duration(seconds: 9));
      if (result == null && !route.isActive) {
        inFlight = null;
        return null;
      }
    } on TimeoutException catch (error) {
      onCancelled?.call();
      inFlight = null;
      failure = error;
    } catch (error) {
      failure = error;
      inFlight = null;
    } finally {
      loadFinished = true;
      cancelled = !route.isActive;
      if (route.isActive) navigator.removeRoute(route);
    }
    if (cancelled || !context.mounted) return null;
    if (failure == null) return result;
    if (onFailure != null) {
      onFailure(failure);
      return null;
    }
    final retry = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        content: Semantics(
          liveRegion: true,
          child: Text(safeLineLoadError(failure, dialogContext)),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(viewerText(dialogContext, 'Cancel', 'ပယ်ဖျက်မယ်')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(viewerText(dialogContext, 'Retry', 'ပြန်စမ်းမယ်')),
          ),
        ],
      ),
    );
    if (retry != true || !context.mounted) return null;
  }
}
