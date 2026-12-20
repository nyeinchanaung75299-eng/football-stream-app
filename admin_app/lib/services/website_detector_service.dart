import 'admin_identity.dart';
import 'error_logging.dart';
import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../network_endpoints.dart';
import '../source_route_policy.dart';

class WebsiteScanResult {
  const WebsiteScanResult({
    required this.links,
    required this.notes,
    required this.mode,
    this.partial = false,
    this.diagnostics = const {},
  });

  final List<Map<String, String>> links;
  final String notes;
  final String mode;
  final bool partial;
  final Map<String, Object?> diagnostics;
}

/// Server-side HTML scan for public, authorized pages. Requests go only to
/// the NCA authenticated Worker, never to arbitrary user URLs from the web UI.
class WebsiteDetectorService {
  const WebsiteDetectorService();

  Future<WebsiteScanResult> scan(String websiteUrl, {bool browser = false, required bool authorized}) async {
    if (!authorized) throw StateError('Confirm you have permission to inspect this page.');
    final token = await AdminIdentity.accessToken();
    if (token == null || token.isEmpty) {
      throw StateError('Please sign in to Admin before scanning.');
    }

    final client = http.Client();
    try {
      // Determine reachability before scanning. Only one provider/browser
      // scan runs at a time; a slow scan is never raced through other gateways.
      final preferred = await sourceRoutePolicy.preferred();
      final bases = <String>{preferred, ...publicApiBases()}.toList();
      final clock = Stopwatch()..start();
      var refreshed = false;
      var bearer = token;
      String lastFailure = 'No scanner gateway responded.';
      for (final base in bases) {
        if (clock.elapsed >= Duration(seconds: browser ? 5 : 30)) break;
        try {
          final response = await client.post(
            Uri.parse(base + (browser
                ? '/admin/stream-detect-browser'
                : '/admin/stream-detect')),
            headers: {
              'Authorization': 'Bearer ' + bearer,
              'Content-Type': 'application/json',
              'Accept': 'application/json',
            },
            body: jsonEncode({
              'url': websiteUrl.trim(),
              'authorized': authorized,
            }),
          ).timeout(Duration(
              seconds: browser
                  ? 23
                  : (30 - clock.elapsed.inSeconds).clamp(5, 25)));
          dynamic payload;
          try {
            payload = jsonDecode(response.body);
          } on FormatException {
            if (response.statusCode == 402 || response.statusCode == 404 || response.statusCode >= 500) {
              lastFailure = 'Gateway returned HTTP ${response.statusCode}.';
              throw StateError(lastFailure);
            }
            throw const FormatException('Invalid website scanner response.');
          }
          if (response.statusCode == 401 && !refreshed) {
            refreshed = true;
            final next = await AdminIdentity.accessToken(refresh: true);
            if (next != null && next.isNotEmpty) {
              bearer = next;
              continue; // same base is not retried; next base uses new token
            }
          }
          if (response.statusCode == 404) {
            lastFailure = 'Scanner route not found on ${Uri.parse(base).host}.';
            throw StateError(lastFailure);
          }
          if (browser && payload is Map &&
              (payload['code'] == 'browser_disabled' ||
               payload['code'] == 'browser_unavailable')) {
            throw StateError(payload['error']?.toString() ??
                'Cloudflare Browser Run Free mode is unavailable.');
          }
          if (response.statusCode >= 500) {
            lastFailure = 'Gateway returned HTTP ${response.statusCode}.';
            // A-10: a 5xx may mean the scan already ran; never duplicate
            // it on another gateway. Fail over only on connection errors
            // (request provably not sent) and 404 route-missing.
            throw StateError('Website scan failed on the server. Try again once.');
          }
          if (response.statusCode >= 400) {
              throw StateError(
                'Website scan was rejected (HTTP ${response.statusCode}). Check the URL and permission.');
          }
          if (payload is! Map || payload['ok'] != true ||
              payload['links'] is! List) {
            throw const FormatException('Invalid website scanner results.');
          }
          final rows = (payload['links'] as List)
              .whereType<Map>()
              .map((row) => <String, String>{
                    'url': (row['url'] ?? '').toString(),
                    'type': (row['type'] ?? '').toString(),
                    'referer': (row['referer'] ?? '').toString(),
                    'origin': (row['origin'] ?? '').toString(),
                  })
              .where((row) {
                final uri = Uri.tryParse(row['url']!);
                return uri != null &&
                    const {'http', 'https'}.contains(uri.scheme) &&
                    uri.host.isNotEmpty &&
                    const {'hls', 'dash', 'mp4', 'flv'}.contains(row['type']);
              })
              .take(35)
              .toList(growable: false);
          return WebsiteScanResult(
            links: rows,
            notes: (payload['notes'] ?? '').toString(),
            mode: (payload['mode'] ?? 'html-scan').toString(),
            partial: payload['partial'] == true,
            diagnostics: payload['diagnostics'] is Map
                ? (payload['diagnostics'] as Map).map(
                    (k, v) => MapEntry(
                      k.toString(),
                      (v is int || v is bool) ? v : null,
                    ),
                  )
                : const {},
          );
        } on StateError {
          rethrow;
        } on TimeoutException {
          lastFailure = browser
              ? 'Browser scan timed out. Try again once or use HTML mode.'
              : 'Gateway timed out while scanning the website.';
          break; // timeout: scan may still run server-side; do not duplicate
        } on http.ClientException {
          lastFailure = 'Could not reach ${Uri.parse(base).host} from this network.';
        } catch (error, stack) {
          logCaughtError('website detector', error, stack);
          lastFailure = 'Gateway response could not be read.';
        }
      }
      throw StateError(
        browser
          ? 'Browser network detection did not finish. $lastFailure'
          : 'Website scanner connection failed. $lastFailure '
              'Try another connection if this continues.',
      );
    } finally {
      client.close();
    }
  }
}
