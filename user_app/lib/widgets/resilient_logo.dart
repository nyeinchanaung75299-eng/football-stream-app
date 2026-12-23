import 'dart:async';

import 'package:flutter/material.dart';
import '../repository_logo.dart';
import '../viewer_preferences.dart';

/// Keep a failed transport from removing a badge which another route serves.
///
/// V28: each candidate gets a per-attempt timeout (a blocked host must not
/// stall the badge serially), failing hosts are remembered for the session
/// and skipped, decode size matches the display box, and non-HTTPS logo
/// URLs are never fetched.
class ResilientLogo extends StatefulWidget {
  const ResilientLogo({
    super.key,
    required this.value,
    required this.fallback,
    this.channelId,
    this.width,
    this.height,
    this.fit = BoxFit.contain,
  });
  final String value;
  final String? channelId;
  final Widget fallback;
  final double? width, height;
  final BoxFit fit;

  // V3-5: failure memory is per-URL (404) or per-host with a short TTL
  // (transport), never session-long host poisoning from one bad badge.
  static final Map<String, DateTime> _failedUntil = {};

  @visibleForTesting
  static void resetFailedHostsForTest() => _failedUntil.clear();

  @override
  State<ResilientLogo> createState() => _ResilientLogoState();
}

class _ResilientLogoState extends State<ResilientLogo> {
  late List<String> _urls;
  int _index = 0;
  Timer? _timeout;

  @override
  void initState() {
    super.initState();
    _urls = _candidates();
    _armTimeout();
  }

  @override
  void didUpdateWidget(covariant ResilientLogo oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.value != widget.value ||
        oldWidget.channelId != widget.channelId) {
      _urls = _candidates();
      _index = 0;
      _armTimeout();
    }
  }

  @override
  void dispose() {
    _timeout?.cancel();
    super.dispose();
  }

  List<String> _candidates() {
    final all = logoCandidates(widget.value, channelId: widget.channelId)
        .where((url) => Uri.tryParse(url)?.scheme == 'https')
        .toList();
    // Prefer hosts that have not failed this session; keep failed ones as
    // a last resort only when nothing else exists.
    final now = DateTime.now();
    ResilientLogo._failedUntil.removeWhere((_, until) => !until.isAfter(now));
    final fresh = all
        .where((url) =>
            !ResilientLogo._failedUntil.containsKey(url) &&
            !ResilientLogo._failedUntil.containsKey(Uri.parse(url).host))
        .toList();
    return fresh.isNotEmpty ? fresh : all;
  }

  void _armTimeout() {
    _timeout?.cancel();
    if (_index >= _urls.length) return;
    _timeout =
        Timer(const Duration(seconds: 3), () => _advance(failed: true, timedOut: true));
  }

  void _advance({required bool failed, bool notFound = false, bool timedOut = false}) {
    if (!mounted || _index >= _urls.length) return;
    if (failed) {
      final url = _urls[_index];
      final host = Uri.tryParse(url)?.host;
      // V-31: cancel/evict the abandoned download, including the
      // data-saver thumbnail variant actually displayed.
      unawaited(NetworkImage(url).evict());
      if (url.contains('img.sofascore.com')) {
        unawaited(
            NetworkImage('$url${url.contains('?') ? '&' : '?'}w=128').evict());
      }
      if (timedOut) {
        // A timeout is not host poisoning: remember only this URL briefly.
        ResilientLogo._failedUntil[url] =
            DateTime.now().add(const Duration(seconds: 60));
      } else if (notFound) {
        ResilientLogo._failedUntil[url] =
            DateTime.now().add(const Duration(minutes: 10));
      } else if (host != null && host.isNotEmpty) {
        ResilientLogo._failedUntil[host] =
            DateTime.now().add(const Duration(minutes: 5));
      }
    }
    setState(() => _index++);
    _armTimeout();
  }

  @override
  Widget build(BuildContext context) {
    // Viewer-38e/11: decode near display size, show the shield placeholder
    // while loading (no blank pop-in), and keep logos out of semantics;
    // the surrounding card/button carries the accessible label.
    final dpr = MediaQuery.devicePixelRatioOf(context);
    // Decode by width only: passing cacheWidth AND cacheHeight forces an
    // exact-size resize that stretches non-square logos (e.g. wide TNT
    // badges squeezed into a square). Width-only keeps the aspect ratio;
    // BoxFit.contain then letterboxes inside the display box.
    final fullCacheW = widget.width == null || !widget.width!.isFinite
        ? 384
        : (widget.width! * dpr).ceil().clamp(48, 512);
    // Data saver (checklist 59): decode logos at half width; the
    // contain fit keeps the same box, only bytes/sharpness drop.
    // V-25: low-end mode also decodes smaller logos (less memory/CPU),
    // not only less animation.
    final cacheW = ViewerPreferences.instance.dataSaver ||
            ViewerPreferences.instance.lowEndMode
        ? (fullCacheW ~/ 2).clamp(48, 512)
        : fullCacheW;
    if (_index >= _urls.length) {
      return ExcludeSemantics(child: widget.fallback);
    }
    var displayUrl = _urls[_index];
    if (ViewerPreferences.instance.dataSaver &&
        displayUrl.contains('img.sofascore.com')) {
      displayUrl = '$displayUrl${displayUrl.contains('?') ? '&' : '?'}w=128';
    }
    return ExcludeSemantics(
      child: Image.network(
        displayUrl,
        key: ValueKey(displayUrl),
        width: widget.width,
        height: widget.height,
        fit: widget.fit,
        cacheWidth: cacheW,
        filterQuality: FilterQuality.medium,
        webHtmlElementStrategy: WebHtmlElementStrategy.fallback,
        frameBuilder: (_, child, frame, wasSynchronouslyLoaded) {
          if (wasSynchronouslyLoaded || frame != null) {
            _timeout?.cancel();
            return child;
          }
          return SizedBox(
            width: widget.width,
            height: widget.height,
            child: widget.fallback,
          );
        },
        errorBuilder: (_, error, ___) {
          // Advance after this frame; errorBuilder runs during build.
          final status = error is NetworkImageLoadException
              ? error.statusCode
              : null;
          WidgetsBinding.instance.addPostFrameCallback(
            (_) => _advance(failed: true, notFound: status == 404),
          );
          return SizedBox(
            width: widget.width,
            height: widget.height,
            child: widget.fallback,
          );
        },
      ),
    );
  }
}
