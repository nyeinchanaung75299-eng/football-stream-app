import 'dart:convert';
import 'dart:js_interop';

import 'package:flutter/material.dart';

import 'viewer_language.dart';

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
    _openExternalTab(url.toJS, '_blank'.toJS, 'noopener,noreferrer'.toJS);
  }

  static void prewarm({required List<Map<String, dynamic>> sources}) {
    if (sources.isEmpty) return;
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
        // Viewer-31: warn before leaving the app; never navigate silently.
        if (context != null && context.mounted) {
          final open = await showDialog<bool>(
            context: context,
            builder: (dialogContext) => AlertDialog(
              title: Text(viewerText(dialogContext,
                  'This line opens outside NCA', 'ဒီလိုင်းက NCA အပြင်မှာ ဖွင့်မည်')),
              content: Text(viewerText(dialogContext,
                  'This line cannot play inside NCA on the web, so it opens in your browser player. Use the browser Back button to return, or choose another line.',
                  'ဒီလိုင်းကို web တွင် NCA အတွင်း မဖွင့်နိုင်သဖြင့် browser player တွင် ဖွင့်မည်။ ပြန်လာရန် browser Back နှိပ်ပါ သို့မဟုတ် အခြားလိုင်း ရွေးပါ။')),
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
        final sourcePage = (selected['referer'] ?? '').toString().trim();

        // Directly opening the raw Fawa HLS endpoint loses the Referer/Origin
        // context and nginx returns 403. Open the source match page instead;
        // that page then loads its HLS stream with the headers it expects.
        if (sourcePage.startsWith('http://') ||
            sourcePage.startsWith('https://')) {
          _navigateTopLevel(sourcePage.toJS);
        } else {
          _navigateTopLevel(url.toJS);
        }
        return;
      }
    }

    _openFootballPlayer(
      jsonEncode(sources).toJS,
      selectedIndex.toJS,
      (title ?? 'Football Live').toJS,
      (matchId ?? '').toJS,
      (sessionId ?? '').toJS,
      (watchTappedAtMs ?? 0).toJS,
    );
  }

  static Future<void> updateSources({
    required List<Map<String, dynamic>> sources,
    required String sessionId,
  }) async {
    _updateFootballPlayerSources(jsonEncode(sources).toJS, sessionId.toJS);
  }
}
