import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import '../services/detector_ad_block.dart';

/// Android/iOS pop-up-restricted source player.
///
/// Loads the publisher page in an embedded WebView so its own player runs in
/// a browser context (some HLS hosts, e.g. Roxie's, sit behind Cloudflare
/// and refuse the standalone player's requests). Pop-ups and new windows are
/// denied; only http/https navigation is allowed. This does not bypass any
/// site access control: the page loads exactly as it would in a browser.
class SourcePlayerFrame extends StatefulWidget {
  const SourcePlayerFrame({super.key, required this.sourceUrl});

  final Uri sourceUrl;

  @override
  State<SourcePlayerFrame> createState() => _SourcePlayerFrameState();
}

class _SourcePlayerFrameState extends State<SourcePlayerFrame> {
  bool _loading = true;
  String? _error;
  bool _initialLoadDone = false;
  final _redirectDeadline =
      DateTime.now().add(const Duration(seconds: 30));

  @override
  Widget build(BuildContext context) {
    if (!Platform.isAndroid && !Platform.isIOS) {
      return const Center(
        child: Text(
          'Pop-up-restricted playback is available in NCA Admin on '
          'Android, iOS and Web. Use Open Original Player here.',
          textAlign: TextAlign.center,
        ),
      );
    }
    return Stack(
      children: [
        InAppWebView(
          initialUrlRequest: URLRequest(url: WebUri(widget.sourceUrl.toString())),
          initialSettings: InAppWebViewSettings(
            javaScriptEnabled: true,
            mediaPlaybackRequiresUserGesture: false,
            allowsInlineMediaPlayback: true,
            allowFileAccess: false,
            allowContentAccess: false,
            javaScriptCanOpenWindowsAutomatically: false,
            supportMultipleWindows: false,
            useShouldOverrideUrlLoading: true,
            // The default WebView UA carries a "; wv" marker that some
            // stream hosts reject; present as the mobile browser the
            // publisher player is built for.
            userAgent:
                'Mozilla/5.0 (Linux; Android 13; Mobile) '
                'AppleWebKit/537.36 (KHTML, like Gecko) '
                'Chrome/120.0.0.0 Mobile Safari/537.36',
          ),
          shouldOverrideUrlLoading: (controller, action) async {
            // A2-7: same intended-host / gambling-hijack guard as the
            // Stream Detector; this player must not be walked onto an
            // ad or betting page by script or a stolen tap.
            final blocked = shouldBlockDetectorNavigation(
              url: action.request.url,
              isMainFrame: action.isForMainFrame,
              currentHost: widget.sourceUrl.host,
              intendedHost: widget.sourceUrl.host,
              hasGesture: action.hasGesture,
              isRedirect: action.isRedirect,
              allowRedirect: !_initialLoadDone &&
                  DateTime.now().isBefore(_redirectDeadline),
            );
            return blocked
                ? NavigationActionPolicy.CANCEL
                : NavigationActionPolicy.ALLOW;
          },
          onCreateWindow: (controller, action) async => false,
          onLoadStop: (controller, url) {
            if (url != null && url.scheme != 'about') {
              _initialLoadDone = true;
            }
            if (mounted) setState(() => _loading = false);
          },
          onReceivedError: (controller, request, error) {
            if (request.isForMainFrame == true && mounted) {
              setState(() {
                _loading = false;
                _error = 'Could not load the source page. '
                    'Check the connection and try Open Original Player.';
              });
            }
          },
        ),
        if (_loading)
          const Center(child: CircularProgressIndicator()),
        if (_error != null)
          Center(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Text(_error!, textAlign: TextAlign.center),
            ),
          ),
      ],
    );
  }
}
