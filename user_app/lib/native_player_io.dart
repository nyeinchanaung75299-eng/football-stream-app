import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart' as launcher;

import 'analytics_service.dart';
import 'error_logging.dart';
import 'screens/ios_player_page.dart';
import 'viewer_language.dart';
import 'viewer_preferences.dart';
import 'line_report_service.dart';
import 'viewer_connectivity.dart';
import 'viewer_helpers.dart';

class NativePlayer {
  static void openExternalPage(String url) {
    final page = Uri.tryParse(url);
    if (page == null ||
        page.scheme != 'https' ||
        page.host.isEmpty ||
        page.userInfo.isNotEmpty) {
      return;
    }
    unawaited(
      launcher
          .launchUrl(page, mode: launcher.LaunchMode.externalApplication)
          .catchError((Object e, StackTrace s) {
        logCaughtError('open external page', e, s);
        return false;
      }),
    );
  }

  static const MethodChannel _channel = MethodChannel(
    'football_stream/native_player',
  );
  static bool _eventHandlerInstalled = false;
  static String _iosSessionId = '';
  static String _androidSessionId = '';
  static List<Map<String, dynamic>>? _iosSources;
  static ValueNotifier<int>? _iosSourceUpdates;

  static final Map<String, DateTime> _prewarmedHosts = {};

  // Warm DNS for the first line hosts while the picker is shown, so the
  // tap-to-first-frame path skips one lookup. DNS only: no manifest or
  // segment fetch (no token burn, no Vercel traffic), skipped entirely
  // under data-saver.
  static void prewarm({required List<Map<String, dynamic>> sources}) {
    // V2-27/V-25: bounded TTL host set; skip on metered/data-saver/low-end.
    if (ViewerPreferences.instance.dataSaver ||
        ViewerPreferences.instance.lowEndMode ||
        viewerConnectivityCached().metered) {
      return;
    }
    final now = DateTime.now();
    _prewarmedHosts.removeWhere(
        (_, at) => now.difference(at) > const Duration(minutes: 10));
    var warmed = 0;
    for (final source in sources) {
      if (warmed >= 2) break;
      final uri = Uri.tryParse(
          (source['url'] ?? source['stream_url'] ?? '').toString().trim());
      if (uri == null || uri.host.isEmpty) continue;
      if (uri.host.endsWith('.vercel.app')) continue;
      if (_prewarmedHosts.containsKey(uri.host)) continue;
      if (_prewarmedHosts.length >= 32) {
        _prewarmedHosts.remove(_prewarmedHosts.keys.first);
      }
      _prewarmedHosts[uri.host] = now;
      warmed++;
      unawaited(InternetAddress.lookup(uri.host)
          .timeout(const Duration(seconds: 3))
          .then((_) {}, onError: (Object _) {}));
    }
  }

  static void _ensureEventHandler() {
    if (_eventHandlerInstalled) return;
    _eventHandlerInstalled = true;

    _channel.setMethodCallHandler((call) async {
      if (call.method != 'playerEvent') return;

      final raw = call.arguments;
      if (raw is! Map) return;

      final event = raw['event']?.toString().trim() ?? '';
      if (event.isEmpty) return;

      final properties = <String, Object>{};
      final rawProperties = raw['properties'];
      if (rawProperties is Map) {
        rawProperties.forEach((key, value) {
          if (key != null && value != null) {
            properties[key.toString()] = value as Object;
          }
        });
      }

      // V-9: Android player report goes to the Dart report queue + flush,
      // not analytics only. V-25: session data estimate from playback.
      if (event == 'broken line reported') {
        final matchId = properties['match_id']?.toString();
        final lineId = properties['line_id']?.toString();
        await ViewerPreferences.instance.queueReport({
          'category': 'not_opening',
          if (matchId != null && matchId.isNotEmpty) 'matchId': matchId,
          if (lineId != null && lineId.isNotEmpty) 'lineId': lineId,
          'at': DateTime.now().toUtc().toIso8601String(),
        });
        unawaited(flushLineReports());
      }
      // V-24 (partial remainder): Android now reports the highlight
      // position at session end (previously only iOS saved it), and a
      // completed highlight clears the resume prompt.
      if (event == 'playback session ended' &&
          properties['viewer_tab']?.toString() == 'hl') {
        final matchId = properties['match_id']?.toString() ?? '';
        final position = properties['position_seconds'];
        final duration = properties['duration_seconds'];
        if (matchId.isNotEmpty && position is num) {
          final resume = highlightResumeSeconds(
            positionSeconds: position.toInt(),
            durationSeconds: duration is num ? duration.toInt() : 0,
          );
          if (resume != null) {
            await ViewerPreferences.instance
                .saveHighlightPosition(matchId, resume);
          } else if (position >= 10) {
            await ViewerPreferences.instance.clearHighlightPosition(matchId);
          }
        }
      }
      final watchedSeconds = properties['watched_seconds'];
      if (watchedSeconds is num && watchedSeconds > 0) {
        ViewerPreferences.instance.addSessionDataMb(estimateDataMb(
          seconds: watchedSeconds.toInt(),
          height: lineHeight(properties['resolution']),
        ));
      }
      await AnalyticsService.capture(event, properties: properties);
    });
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
    if (Platform.isIOS) {
      if (context == null || !context.mounted) {
        throw StateError(
          'An active screen is required to open the iOS player.',
        );
      }
      final activeSources = List<Map<String, dynamic>>.of(sources);
      final sourceUpdates = ValueNotifier<int>(0);
      _iosSessionId = sessionId ?? '';
      _iosSources = activeSources;
      _iosSourceUpdates = sourceUpdates;
      unawaited(
        Navigator.of(context).push<void>(
          MaterialPageRoute<void>(
            builder: (_) => IOSPlayerPage(
              sources: activeSources,
              sourceUpdates: sourceUpdates,
              onClosed: () {
                if (identical(_iosSourceUpdates, sourceUpdates)) {
                  _iosSessionId = '';
                  _iosSources = null;
                  _iosSourceUpdates = null;
                }
                sourceUpdates.dispose();
              },
              selectedIndex: selectedIndex,
              title: title ?? 'Football Live',
              matchId: matchId ?? '',
              watchTappedAtMs: watchTappedAtMs,
              startPositionSeconds: startPositionSeconds,
              scoreLabel: scoreLabel,
            ),
          ),
        ),
      );
      return;
    }
    _ensureEventHandler();
    _androidSessionId = sessionId ?? '';
    // V3-35: sources via a session file; only its path crosses the
    // MethodChannel/Intent (no TransactionTooLargeException).
    final sourcesFile = await _writeSourcesFile(sources);
    await _channel.invokeMethod<void>('openPlayer', {
      'sourcesFile': sourcesFile,
      'language': ViewerLanguageController.instance.choice,
      'selectedIndex': selectedIndex,
      'title': title ?? 'Football Live',
      'matchId': matchId ?? '',
      'sessionId': sessionId ?? '',
      'watchTappedAtMs': watchTappedAtMs,
      'startPositionSeconds': startPositionSeconds,
      'scoreLabel': scoreLabel ?? '',
      'sleepTimerMinutes': ViewerPreferences.instance.sleepTimerMinutes,
      'backgroundPlay': ViewerPreferences.instance.backgroundPlay,
      'statsForNerds': ViewerPreferences.instance.statsForNerds,
      'dataSaver': ViewerPreferences.instance.dataSaver,
    });
  }

  static Future<String> _writeSourcesFile(
      List<Map<String, dynamic>> sources) async {
    final file = File(
        '${Directory.systemTemp.path}/nca_sources_${DateTime.now().microsecondsSinceEpoch}.json');
    await file.writeAsString(jsonEncode(sources), flush: true);
    // V-33: prune old token-bearing source files (keep the newest) in
    // the background; scanning the temp dir must not delay playback.
    unawaited(() async {
      try {
        final cutoff = DateTime.now().subtract(const Duration(hours: 1));
        await for (final entity in Directory.systemTemp.list()) {
          if (entity is File &&
              entity.path != file.path &&
              entity.path.contains('nca_sources_') &&
              (await entity.stat()).modified.isBefore(cutoff)) {
            await entity.delete();
          }
        }
      } catch (error, stack) {
        logCaughtError('sources file prune', error, stack);
      }
    }());
    return file.path;
  }

  static Future<void> updateSources({
    required List<Map<String, dynamic>> sources,
    required String sessionId,
  }) async {
    if (sessionId.isEmpty) return;
    if (Platform.isIOS) {
      final active = _iosSources;
      final updates = _iosSourceUpdates;
      if (_iosSessionId != sessionId || active == null || updates == null) {
        return;
      }
      // V-13: identity-set merge — reordered prefix still merges new
      // rows, existing selection/order is preserved.
      String identity(Map<String, dynamic> row) =>
          '${row['id'] ?? ''}|${row['url'] ?? row['stream_url'] ?? ''}'
          '|${row['referer'] ?? ''}|${row['origin'] ?? ''}'
          '|${row['keyId'] ?? ''}|${row['clearkeyLicenseUrl'] ?? ''}';
      final known = active.map(identity).toSet();
      final additions =
          sources.where((row) => known.add(identity(row))).toList();
      if (additions.isEmpty) return;
      active.addAll(additions);
      updates.value += 1;
      return;
    }
    final payload = <String, Object>{
      'sourcesFile': await _writeSourcesFile(sources),
      'sessionId': sessionId,
    };
    // A very fast backup can arrive while Android is still creating the player
    // Activity. Retry briefly without ever delivering to a newer session.
    for (var attempt = 0; attempt < 3; attempt++) {
      if (_androidSessionId != sessionId) return;
      final accepted = await _channel.invokeMethod<bool>(
        'updatePlayerSources',
        payload,
      );
      if (accepted == true) return;
      if (attempt < 2) {
        await Future<void>.delayed(const Duration(milliseconds: 150));
      }
    }
  }
}
