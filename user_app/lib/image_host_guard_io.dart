import 'dart:io';

import 'error_logging.dart';
import 'viewer_helpers.dart';

/// V-21 (partial remainder): resolve [host] and reject when any answer
/// is a private/reserved address (DNS rebinding: a public hostname
/// pointing at 127.0.0.1 / LAN). Fails closed — an unresolvable or
/// timed-out host simply gets no campaign image. A residual TOCTOU
/// window remains (the HTTP client re-resolves), which only a pinned-IP
/// fetch or an operator host allowlist can fully close; the allowlist
/// still needs the operator's image-host list, which is not in the repo
/// (Admin enters arbitrary HTTPS image URLs today).
Future<bool> imageHostResolvesToPrivate(String host) async {
  try {
    final addresses = await InternetAddress.lookup(host)
        .timeout(const Duration(seconds: 2));
    if (addresses.isEmpty) return true;
    return addresses.any((address) =>
        address.isLoopback ||
        address.isLinkLocal ||
        address.isMulticast ||
        isPrivateIpBytes(address.rawAddress));
  } catch (error, stack) {
    logCaughtError('image host resolve', error, stack);
    return true;
  }
}
