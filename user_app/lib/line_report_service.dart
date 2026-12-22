import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'error_logging.dart';
import 'network_endpoints.dart';
import 'viewer_preferences.dart';

/// Broken-line report delivery (checklist 15).
///
/// Reports were previously only queued on-device + sent as an analytics
/// event, so they never reached Admin. The Worker already exposes
/// `POST /reports` (ids/category only, reporter stored as a hash).
/// Delivery goes to the Cloudflare bases only — never Vercel (its relay
/// blocks public POST and free-plan usage must not grow). A failed send
/// stays in the local queue and is retried on the next report.
final _uuid = RegExp(
  r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
  caseSensitive: false,
);

/// Pure payload builder (testable): only ids/category leave the device,
/// never a stream URL, referer or key. Non-UUID ids (source-browser
/// rows) travel as a URL-free `target_key`.
Map<String, dynamic>? lineReportPayload(Map<String, String> report) {
  final category = report['category'] ?? '';
  if (!const {'not_opening', 'buffering', 'no_audio', 'wrong_match', 'other'}
      .contains(category)) {
    return null;
  }
  String? uuidOf(String? value) =>
      value != null && _uuid.hasMatch(value) ? value.toLowerCase() : null;
  final matchId = uuidOf(report['matchId']);
  final channelId = uuidOf(report['channelId']);
  final lineId = uuidOf(report['lineId']);
  final rawTarget = report['matchId'] ?? report['channelId'] ?? report['lineId'];
  final targetKey = (matchId ?? channelId ?? lineId) != null
      ? null
      : rawTarget?.replaceAll(RegExp(r'[^A-Za-z0-9:_-]'), '-');
  if (matchId == null && channelId == null && lineId == null &&
      (targetKey == null || targetKey.isEmpty)) {
    return null;
  }
  return {
    'category': category,
    if (matchId != null) 'match_id': matchId,
    if (channelId != null) 'channel_id': channelId,
    if (lineId != null) 'line_id': lineId,
    if (targetKey != null) 'target_key': targetKey.substring(
        0, targetKey.length > 200 ? 200 : targetKey.length),
  };
}

bool _flushing = false;
DateTime? _flushBackoffUntil;

/// Send up to 5 queued reports; delivered (or permanently capped)
/// reports leave the queue, failures stay for the next attempt.
Future<void> flushLineReports({http.Client? client}) async {
  if (_flushing) return;
  // V-9: 429 is not delivery — keep queued with backoff.
  if (_flushBackoffUntil != null &&
      DateTime.now().isBefore(_flushBackoffUntil!)) {
    return;
  }
  _flushing = true;
  final ownClient = client == null;
  final httpClient = client ?? http.Client();
  try {
    final prefs = ViewerPreferences.instance;
    await prefs.load();
    final queued = List<Map<String, String>>.from(prefs.reportQueue);
    if (queued.isEmpty) return;
    String? installationId;
    try {
      installationId = (await SharedPreferences.getInstance())
          .getString('nca_install_id');
    } catch (error, stack) {
      logCaughtError('line report installation id', error, stack);
    }
    var sent = 0;
    for (final report in queued) {
      if (sent >= 5) break;
      final payload = lineReportPayload(report);
      if (payload == null) {
        await prefs.removeReport(report);
        continue;
      }
      if (installationId != null && _uuid.hasMatch(installationId)) {
        payload['installation_id'] = installationId;
      }
      var delivered = false;
      for (final base in const [cloudflarePublicBase, cloudflarePublicBaseAlt]) {
        try {
          final response = await httpClient
              .post(
                Uri.parse('$base/reports'),
                headers: const {'Content-Type': 'application/json'},
                body: jsonEncode(payload),
              )
              .timeout(const Duration(seconds: 6));
          if (response.statusCode == 200) {
            delivered = true;
            break;
          }
          if (response.statusCode == 429) {
            _flushBackoffUntil =
                DateTime.now().add(const Duration(minutes: 30));
            break;
          }
        } catch (error, stack) {
          logCaughtError('line report send', error, stack);
        }
      }
      if (!delivered) break; // offline/blocked: keep the rest queued
      await prefs.removeReport(report);
      sent++;
    }
  } finally {
    _flushing = false;
    if (ownClient) httpClient.close();
  }
}
