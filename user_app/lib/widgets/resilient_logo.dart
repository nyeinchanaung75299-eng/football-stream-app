import 'package:flutter/material.dart';
import '../repository_logo.dart';

/// Keep a failed transport from removing a badge which another route serves.
class ResilientLogo extends StatelessWidget {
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
  @override
  Widget build(BuildContext context) {
    final urls = logoCandidates(value, channelId: channelId);
    // Viewer-38e/11: decode near display size, show the shield placeholder
    // while loading (no blank pop-in), and keep logos out of semantics;
    // the surrounding card/button carries the accessible label.
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final cacheW = width == null ? 192 : (width! * dpr).ceil().clamp(48, 384);
    Widget imageAt(int index) => index >= urls.length
        ? fallback
        : Image.network(
            urls[index],
            width: width,
            height: height,
            fit: fit,
            cacheWidth: cacheW,
            filterQuality: FilterQuality.medium,
            webHtmlElementStrategy: WebHtmlElementStrategy.fallback,
            frameBuilder: (_, child, frame, wasSynchronouslyLoaded) =>
                wasSynchronouslyLoaded || frame != null
                    ? child
                    : SizedBox(width: width, height: height, child: fallback),
            errorBuilder: (_, __, ___) => imageAt(index + 1),
          );
    return ExcludeSemantics(child: imageAt(0));
  }
}
