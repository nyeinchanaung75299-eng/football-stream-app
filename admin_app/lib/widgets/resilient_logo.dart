import 'package:flutter/material.dart';
import '../services/repository_logo.dart';

/// Keep a failed transport from removing a badge which another route serves.
class ResilientLogo extends StatelessWidget {
  const ResilientLogo(
      {super.key,
      required this.value,
      required this.fallback,
      this.channelId,
      this.width,
      this.height,
      this.fit = BoxFit.contain});
  final String value;
  final String? channelId;
  final Widget fallback;
  final double? width, height;
  final BoxFit fit;
  /// Remembered working candidate per logo value, so repeat renders skip
  /// routes that already failed (A-83). Bounded.
  static final _remembered = <String, int>{};

  @override
  Widget build(BuildContext context) {
    final urls = logoCandidates(value, channelId: channelId);
    Widget imageAt(int index) => index >= urls.length
        ? fallback
        : Image.network(
            urls[index],
            width: width,
            height: height,
            cacheWidth: width == null ? null : (width! * 2).round(),
            fit: fit,
            filterQuality: FilterQuality.medium,
            webHtmlElementStrategy: WebHtmlElementStrategy.fallback,
            frameBuilder: (context, child, frame, wasSynchronouslyLoaded) {
              if (frame != null) {
                final key = '${channelId ?? ''}::$value';
                _remembered.remove(key);
                _remembered[key] = index;
                while (_remembered.length > 200) {
                  _remembered.remove(_remembered.keys.first);
                }
              }
              return child;
            },
            errorBuilder: (_, __, ___) => imageAt(index + 1),
          );
    final start = (_remembered['${channelId ?? ''}::$value'] ?? 0).clamp(0, urls.length);
    return imageAt(start);
  }
}
