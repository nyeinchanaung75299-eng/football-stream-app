import 'dart:async';

import 'package:flutter/material.dart';
import '../repository_logo.dart';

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

  static final Set<String> _failedHosts = {};

  @visibleForTesting
  static void resetFailedHostsForTest() => _failedHosts.clear();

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
    final fresh = all
        .where((url) => !ResilientLogo._failedHosts.contains(Uri.parse(url).host))
        .toList();
    return fresh.isNotEmpty ? fresh : all;
  }

  void _armTimeout() {
    _timeout?.cancel();
    if (_index >= _urls.length) return;
    _timeout = Timer(const Duration(seconds: 4), () => _advance(failed: true));
  }

  void _advance({required bool failed}) {
    if (!mounted || _index >= _urls.length) return;
    if (failed) {
      final host = Uri.tryParse(_urls[_index])?.host;
      if (host != null && host.isNotEmpty) {
        ResilientLogo._failedHosts.add(host);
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
    final cacheW = widget.width == null
        ? 128
        : (widget.width! * dpr).ceil().clamp(48, 384);
    final cacheH = widget.height == null
        ? cacheW
        : (widget.height! * dpr).ceil().clamp(48, 384);
    if (_index >= _urls.length) {
      return ExcludeSemantics(child: widget.fallback);
    }
    return ExcludeSemantics(
      child: Image.network(
        _urls[_index],
        key: ValueKey(_urls[_index]),
        width: widget.width,
        height: widget.height,
        fit: widget.fit,
        cacheWidth: cacheW,
        cacheHeight: cacheH,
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
        errorBuilder: (_, __, ___) {
          // Advance after this frame; errorBuilder runs during build.
          WidgetsBinding.instance.addPostFrameCallback(
            (_) => _advance(failed: true),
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
