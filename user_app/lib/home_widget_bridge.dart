import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Android home-screen widget bridge (MatchWidgetProvider).
///
/// The widget shows ONE match — the earliest live match, else the next
/// kickoff — from data the app already loaded. Pushing an update is a
/// local MethodChannel + SharedPreferences write: no network, no Vercel,
/// no KV. Updates are deduped by content signature so the 60s feed poll
/// does not churn the launcher when nothing changed.
///
/// Tapping the widget opens MainActivity with a matchId extra; native
/// forwards it here as [pendingMatchId] (also fixing kickoff-reminder
/// taps, which already sent matchId but Dart never read it).
class HomeWidgetBridge {
  static const MethodChannel _channel = MethodChannel(
    'football_stream/home_widget',
  );

  static final ValueNotifier<String?> pendingMatchId = ValueNotifier<String?>(
    null,
  );
  static bool _handlerInstalled = false;
  static String _lastSignature = '';

  @visibleForTesting
  static void resetForTest() {
    _lastSignature = '';
    pendingMatchId.value = null;
  }

  static Future<void> init() async {
    if (!_handlerInstalled) {
      _handlerInstalled = true;
      _channel.setMethodCallHandler((call) async {
        if (call.method == 'openMatch') {
          final id = call.arguments?.toString().trim() ?? '';
          if (id.isNotEmpty) pendingMatchId.value = id;
        }
      });
    }
    try {
      final id = await _channel.invokeMethod<String>('pendingMatchId');
      if (id != null && id.trim().isNotEmpty) {
        pendingMatchId.value = id.trim();
      }
    } on PlatformException {
      // No native side (iOS/web): widget is Android-only.
    } on MissingPluginException {
      // Same as above.
    }
  }

  /// Pick the widget match: earliest live, else next upcoming kickoff,
  /// else null (widget then shows the plain "open NCA" text).
  static Map<String, dynamic>? pickWidgetMatch(
    List<Map<String, dynamic>> rows,
    DateTime now,
  ) {
    Map<String, dynamic>? bestLive;
    DateTime? bestLiveKickoff;
    Map<String, dynamic>? bestNext;
    DateTime? bestNextKickoff;
    for (final row in rows) {
      final kickoff = DateTime.tryParse(row['kickoff_at']?.toString() ?? '');
      const terminal = {'FT', 'AET', 'PEN', 'FINISHED', 'ENDED', 'COMPLETED'};
      final finished =
          row['is_finished'] == true ||
          [
            row['match_status'],
            row['status_short'],
            row['status'],
          ].any((s) => terminal.contains(s?.toString().trim().toUpperCase()));
      final live = row['is_live'] == true && !finished;
      if (live) {
        if (bestLive == null ||
            (kickoff != null &&
                (bestLiveKickoff == null ||
                    kickoff.isBefore(bestLiveKickoff)))) {
          bestLive = row;
          bestLiveKickoff = kickoff;
        }
      } else if (kickoff != null && kickoff.isAfter(now)) {
        if (bestNext == null || kickoff.isBefore(bestNextKickoff!)) {
          bestNext = row;
          bestNextKickoff = kickoff;
        }
      }
    }
    return bestLive ?? bestNext;
  }

  static ({String title, String subtitle, String matchId}) widgetText(
    Map<String, dynamic>? match,
    DateTime now,
  ) {
    if (match == null) {
      return (
        title: 'NCA Football',
        subtitle: 'Tap to open live matches',
        matchId: '',
      );
    }
    final home = (match['home_team'] ?? '').toString().trim();
    final away = (match['away_team'] ?? '').toString().trim();
    final title = home.isEmpty && away.isEmpty
        ? 'NCA Football'
        : '$home vs $away';
    final league = (match['league'] ?? '').toString().trim();
    final live = match['is_live'] == true;
    final kickoff = DateTime.tryParse(match['kickoff_at']?.toString() ?? '');
    final when = live
        ? '● LIVE now'
        : kickoff == null
        ? 'Upcoming'
        : 'Kickoff ${kickoff.toLocal().hour.toString().padLeft(2, '0')}:'
              '${kickoff.toLocal().minute.toString().padLeft(2, '0')}';
    return (
      title: title,
      subtitle: league.isEmpty ? when : '$when · $league',
      matchId: (match['id'] ?? '').toString().trim(),
    );
  }

  /// Push the current pick to the launcher widget (deduped, local only).
  static Future<void> updateFromMatches(List<Map<String, dynamic>> rows) async {
    final text = widgetText(
      pickWidgetMatch(rows, DateTime.now()),
      DateTime.now(),
    );
    final signature = '${text.title}|${text.subtitle}|${text.matchId}';
    if (signature == _lastSignature) return;
    try {
      await _channel.invokeMethod<void>('update', {
        'title': text.title,
        'subtitle': text.subtitle,
        'matchId': text.matchId,
      });
      _lastSignature = signature; // V2-31: only after success
    } on PlatformException {
      // Android-only feature; ignore elsewhere.
    } on MissingPluginException {
      // Android-only feature; ignore elsewhere.
    }
  }
}
