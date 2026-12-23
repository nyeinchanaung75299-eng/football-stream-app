import 'dart:convert';
import 'dart:js_interop';

import 'package:flutter/material.dart';

import 'dart:convert' as convert;

import 'viewer_language.dart';
import 'viewer_preferences.dart';

@JS('window.location.assign')
external void _navigateTopLevel(JSString url);

@JS('window.open')
external void _openExternalTab(
  JSString url,
  JSString target,
  JSString features,
);

@JS('openFootballPlayer')
external void _openFootballPlayer(
  JSString sourcesJson,
  JSNumber selectedIndex,
  JSString title,
  JSString matchId,
  JSString sessionId,
  JSNumber watchTappedAtMs,
  JSNumber startPositionSeconds,
  JSString scoreLabel,
  JSString prefsJson,
);

@JS('updateFootballPlayerSources')
external void _updateFootballPlayerSources(
  JSString sourcesJson,
  JSString sessionId,
);

@JS('prewarmFootballPlayer')
external void _prewarmFootballPlayer(JSString sourcesJson);

class NativePlayer {
  static void openExternalPage(String url) {
    // V2-24: https allowlist validation (was dead/unvalidated).
    final uri = Uri.tryParse(url.trim());
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty) {
      return;
    }
    _openExternalTab(uri.toString().toJS, '_blank'.toJS, 'noopener,noreferrer'.toJS);
  }

  static void prewarm({required List<Map<String, dynamic>> sources}) {
    // V-25: low-end mode skips prewarm work entirely.
    if (sources.isEmpty || ViewerPreferences.instance.lowEndMode) return;
    _prewarmFootballPlayer(jsonEncode(sources).toJS);
  }

  static Future<void> open({
    BuildContext? context,
    required List<Map<String, dynamic>> sources,
    required int selectedIndex,
    String? title,
    String? matchId,
    String? sessionId,
    int? watchTappedAtMs,
    int startPositionSeconds = 0,
    String? scoreLabel,
  }) async {
    if (sources.isNotEmpty &&
        selectedIndex >= 0 &&
        selectedIndex < sources.length) {
      final selected = sources[selectedIndex];
      final url = (selected['url'] ?? selected['stream_url'] ?? '')
          .toString()
          .trim();
      final type = (selected['streamType'] ?? selected['stream_type'] ?? 'auto')
          .toString()
          .toLowerCase();

      // GitHub Pages is HTTPS, so an HTTP HLS line cannot be embedded as a
      // mixed-content subresource. A top-level navigation lets Safari hand
      // the .m3u8 URL to its native HLS player instead.
      if (url.toLowerCase().startsWith('http://') &&
          (type == 'hls' ||
              type == 'm3u8' ||
              url.toLowerCase().contains('.m3u8'))) {
        // W3-12: the referer page is only trusted when it is a known
        // source host or the stream's own host; arbitrary line data must
        // not top-level navigate the user anywhere. The dialog names the
        // destination host either way.
        final sourcePage = (selected['referer'] ?? '').toString().trim();
        final streamHost = Uri.tryParse(url)?.host.toLowerCase() ?? '';
        final refererUri = Uri.tryParse(sourcePage);
        final refererHost = refererUri?.host.toLowerCase() ?? '';
        final trustedReferer = refererUri != null &&
            (refererUri.scheme == 'http' || refererUri.scheme == 'https') &&
            refererUri.userInfo.isEmpty &&
            refererHost.isNotEmpty &&
            (refererHost == streamHost ||
                refererHost == 'fawanews.sc' ||
                refererHost.endsWith('.fawanews.sc'));
        final destination = trustedReferer ? sourcePage : url;
        final destinationHost =
            Uri.tryParse(destination)?.host.toLowerCase() ?? '';
        // Viewer-31: warn before leaving the app; never navigate silently.
        // V2-26: no context = no silent top-level navigation.
        if (context == null || !context.mounted) {
          throw StateError('This line needs confirmation before opening.');
        }
        {
          final open = await showDialog<bool>(
            context: context,
            builder: (dialogContext) => AlertDialog(
              title: Text(viewerText(dialogContext,
                  'This line opens outside NCA', 'ဒီလိုင်းက NCA အပြင်မှာ ဖွင့်မည်')),
              content: Text(viewerText(dialogContext,
                  'This line cannot play inside NCA on the web, so it opens at $destinationHost in your browser. Use the browser Back button to return, or choose another line.',
                  'ဒီလိုင်းကို web တွင် NCA အတွင်း မဖွင့်နိုင်သဖြင့် $destinationHost တွင် browser ဖြင့် ဖွင့်မည်။ ပြန်လာရန် browser Back နှိပ်ပါ သို့မဟုတ် အခြားလိုင်း ရွေးပါ။')),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialogContext, false),
                  child: Text(viewerText(dialogContext,
                      'Choose another line', 'အခြားလိုင်း ရွေးမယ်')),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(dialogContext, true),
                  child: Text(
                      viewerText(dialogContext, 'Open line', 'လိုင်း ဖွင့်မယ်')),
                ),
              ],
            ),
          );
          if (open != true) return;
        }
        // Directly opening the raw Fawa HLS endpoint loses the Referer/Origin
        // context and nginx returns 403. Open the trusted source match page
        // instead; that page then loads its HLS stream with the headers it
        // expects. Untrusted referers fall back to the stream URL itself.
        _navigateTopLevel(destination.toJS);
        return;
      }
    }

    final prefs = ViewerPreferences.instance;
    _openFootballPlayer(
      jsonEncode(sources).toJS,
      selectedIndex.toJS,
      (title ?? 'Football Live').toJS,
      (matchId ?? '').toJS,
      (sessionId ?? '').toJS,
      (watchTappedAtMs ?? 0).toJS,
      startPositionSeconds.toJS,
      (scoreLabel ?? '').toJS,
      // V-15/V2-25: Dart preferences reach the web player.
      convert.jsonEncode({
        'dataSaver': prefs.dataSaver,
        'wifiOnlyHd': prefs.wifiOnlyHd,
        'backgroundPlay': prefs.backgroundPlay,
        'sleepTimerMinutes': prefs.sleepTimerMinutes,
        'statsForNerds': prefs.statsForNerds,
      }).toJS,
    );
  }

  static Future<void> updateSources({
    required List<Map<String, dynamic>> sources,
    required String sessionId,
  }) async {
    _updateFootballPlayerSources(jsonEncode(sources).toJS, sessionId.toJS);
  }
}
